import AppKit
import CoreImage
import OSLog
import VirtualCore
import VirtualUI
import Virtualization

enum ScreenWaitTimeout {
    static func validate(_ value: Double?) throws -> Double {
        let timeout = value ?? Double(AutomationRequest.defaultTimeout)
        let limit = AutomationRequest.timeoutRange.upperBound
        guard AutomationRequest.isValidScreenTimeout(timeout) else {
            throw ControlError(.failure, "Use a screen timeout greater than zero and up to \(limit) seconds.")
        }
        return timeout
    }
}

/// A geometry is valid for one live display. Keep weak references so a previous
/// screenshot can never retain a VM or identify the next VM in the same window.
@MainActor
final class DisplayGeometry {
    let id = UUID()
    var history = ScreenHistory()
    var lastVisualCheck: (interactive: Bool, time: ContinuousClock.Instant)?
    let size: CGSize
    private weak var view: VZVirtualMachineView?
    private weak var display: VZGraphicsDisplay?
    private weak var window: NSWindow?
    private let frame: CGRect
    let minimized: Bool

    static var supportsMinimizedCapture: Bool {
        if #available(macOS 27, *) { return true }
        return false
    }

    init?(_ session: VirtualMachineSessionUI) {
        guard let view = session.displayView(), let window = view.window,
              window.isMiniaturized ? Self.supportsMinimizedCapture : window.isVisible,
              !view.bounds.isEmpty, let display = view.virtualMachine?.graphicsDevices.first?.displays.first,
              display.sizeInPixels.width > 0, display.sizeInPixels.height > 0 else { return nil }
        self.view = view
        self.display = display
        self.window = window
        minimized = window.isMiniaturized
        size = display.sizeInPixels
        frame = view.convert(view.bounds, to: nil)
    }

    func matches(_ session: VirtualMachineSessionUI) -> Bool {
        guard let view, let display, let window else { return false }
        return session.displayView() === view && view.window === window
            && window.isMiniaturized == minimized && (minimized || window.isVisible)
            && view.virtualMachine?.graphicsDevices.first?.displays.first === display
            && display.sizeInPixels == size && view.convert(view.bounds, to: nil) == frame
    }

    nonisolated static func scaledSize(_ size: CGSize, limit: CGFloat = CGFloat(AutomationImage.maximumDimension)) -> CGSize {
        let scale = min(1, limit / max(size.width, size.height))
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }
}

extension VMInput {
    var operation: AutomationActivity.Operation {
        switch self {
        case .key: .key
        case .type: .type
        case .move: .move
        case .click: .click
        case .drag: .drag
        case .scroll: .scroll
        }
    }

    func rescaled(from image: CGSize, to display: CGSize) throws -> Self {
        func scale(_ point: Pixel) throws -> Pixel {
            guard point.x >= 0, point.y >= 0, point.x < Int(image.width), point.y < Int(image.height) else {
                throw ControlError(.failure, "Choose a point inside the latest screenshot.")
            }
            return Pixel(x: Int((CGFloat(point.x) + 0.5) * display.width / image.width),
                         y: Int((CGFloat(point.y) + 0.5) * display.height / image.height))
        }
        switch self {
        case .move(let point): return try .move(scale(point))
        case .click(let point, let button, let count, let flags): return try .click(scale(point), button: button, count: count, modifiers: flags)
        case .drag(let from, let to): return try .drag(from: scale(from), to: scale(to))
        default: return self
        }
    }
}

private extension ControlDisplay {
    init(_ device: VBDisplayDevice) {
        self.init(
            width: device.width,
            height: device.height,
            pixelsPerInch: device.pixelsPerInch,
            automaticallyResizes: device.automaticallyReconfiguresDisplay
        )
    }
}

/// The single owner of display and input work for external requests and built-in actions.
@MainActor
final class VMInteractionService {
    let automation: VMAutomationService
    let security: SecuritySettingsSession
    private let logger = Logger(for: VMInteractionService.self)
    private var activeInput = Set<UUID>()
    private var capturingDisplay = Set<UUID>()
    private var waiting = Set<UUID>()
    private var fileRecordings = [UUID: FileRecording]()

    // vbctl uses native pixels, MCP uses scaled pixels. Never compare across
    // rasterizations or let one interface evict the other’s fingerprints.
    private struct ScreenKey: Hashable {
        let uuid: UUID
        let interface: AutomationInterface
    }
    private var geometry = [ScreenKey: DisplayGeometry]()
    private struct RecentCapture {
        let id = UUID()
        let display: DisplayGeometry
        let timeline: ScreenTimeline
        let end: ContinuousClock.Instant
    }
    private var recent = [ScreenKey: RecentCapture]()

    init(automation: VMAutomationService, security: SecuritySettingsSession) {
        self.automation = automation
        self.security = security
        automation.library.reservations.invalidateHistory = { [weak self] id in self?.clearScreenHistory(for: id) }
        automation.library.reservations.closeSession = { [weak manager = automation.sessionManager] vm in
            try await manager?.closeStoppedSession(for: vm)
        }
    }

    func access(_ vm: VBVirtualMachine) -> VMAccess {
        guard !automation.library.hasIdentifierConflict(vm), let identity = try? AutomationIdentity(vm) else { return .off }
        if let session = automation.sessionManager.session(for: vm),
           session.automationIdentity != identity { return .off }
        return security.effectiveAccess(for: identity)
    }

    func record(_ operation: AutomationActivity.Operation, from source: AutomationActivity.Source, for vm: VBVirtualMachine) {
        guard let identity = try? AutomationIdentity(vm) else { return }
        security.recordAutomationRequest(operation, from: source, for: identity)
    }

    func currentDisplay(of vm: VBVirtualMachine) -> ControlDisplay? {
        let configuration = automation.controller(for: vm)?.liveConfiguration ?? vm.configuration
        return configuration.hardware.displayDevices.first.map(ControlDisplay.init)
    }

    private func requireIdleDisplay(_ id: UUID) throws {
        if activeInput.contains(id) || capturingDisplay.contains(id) || waiting.contains(id) {
            throw ControlError(.busy, "Wait for input or screen capture to finish before changing the display or window.")
        }
    }

    func display(_ change: ControlDisplayChange, in context: VMOperationContext) throws -> ControlDisplay {
        try context.checkAuthorization()
        let vm = context.vm
        if context.interface == .mcp {
            record(change.isEmpty ? .getDisplay : .setDisplay, from: context.source, for: vm)
        }
        if change.isEmpty {
            guard let display = currentDisplay(of: vm) else { throw ControlError(.unsupported, "The virtual machine has no display.") }
            return display
        }

        let controller = try automation.sessionController(for: vm)
        guard controller.state.isRunning || controller.state.isPaused else {
            throw ControlError(.invalidState, "Start the virtual machine before changing its display.")
        }
        guard controller.canEditLiveDisplay, var device = controller.liveConfiguration.hardware.displayDevices.first else {
            throw ControlError(.unsupported, "The display can't be changed right now. This requires macOS 14 or later and an available display.")
        }
        if context.interface == .mcp, change.pixelsPerInch != nil, !controller.liveConfiguration.systemType.supportsDisplayPPI {
            throw ControlError(.unsupported, "Only macOS guests support changing pixel density.")
        }
        if let width = change.width { device.width = width }
        if let height = change.height { device.height = height }
        if let pixelsPerInch = change.pixelsPerInch { device.pixelsPerInch = pixelsPerInch }
        if let automaticallyResizes = change.automaticallyResizes { device.automaticallyReconfiguresDisplay = automaticallyResizes }

        try requireIdleDisplay(vm.uuid)
        // The display may have changed even if saving the configuration fails.
        defer { clearScreenHistory(for: vm.uuid) }
        do {
            try controller.updateLiveDisplay(device)
        } catch where context.interface == .mcp {
            // Framework and persistence errors may contain host paths.
            throw ControlError(.failure, "Couldn’t apply or save the display settings. Check get_display before retrying.")
        }
        return controller.liveConfiguration.hardware.displayDevices.first.map(ControlDisplay.init) ?? ControlDisplay(device)
    }

    func setWindowMinimized(_ minimized: Bool, in context: VMOperationContext) async throws -> WindowDimensions {
        try context.checkAuthorization()
        let vm = context.vm
        guard let session = automation.sessionManager.session(for: vm) else {
            throw ControlError(.invalidState, "Open the virtual machine window first.")
        }
        // Keep input and capture out of the animation, including single screenshots.
        let release = try reserveDisplay(vm.uuid)
        defer {
            release()
            clearScreenHistory(for: vm.uuid)
        }
        guard try await session.setWindowMinimized(minimized),
              automation.sessionManager.session(for: vm) === session else {
            throw ControlError(.invalidState, "Wait for the window to open, exit full screen, and dismiss any sheets.")
        }
        return try window(resizingTo: nil, in: context)
    }

    func window(resizingTo resize: WindowResize?, in context: VMOperationContext) throws -> WindowDimensions {
        try context.checkAuthorization()
        let vm = context.vm
        let size: VirtualMachineSessionUI.WindowSize?
        switch resize {
        case nil: size = nil
        case .preset(.matchDisplay): size = .pixelAccurate
        case .preset(.pointAccurate): size = .pointAccurate
        case .preset(.fitScreen): size = .fitScreen
        case .size(let width, let height):
            guard width > 0, height > 0 else { throw ControlError(.failure, "Window dimensions must be positive.") }
            size = .custom(CGSize(width: width, height: height))
        }

        // Like display settings, window sizing is a management command for vbctl.
        if size != nil, context.interface == .mcp { record(.resizeWindow, from: context.source, for: vm) }
        guard let session = automation.sessionManager.session(for: vm) else {
            throw ControlError(.invalidState, "Open the virtual machine window first.")
        }
        if size != nil { try requireIdleDisplay(vm.uuid) }
        guard let dimensions = session.windowDimensions(resizingTo: size) else {
            throw ControlError(.invalidState, "Wait for the window to open, restore it from the Dock, exit full screen, and dismiss any sheets.")
        }
        if size != nil { clearScreenHistory(for: vm.uuid) }
        return WindowDimensions(width: dimensions.size.width, height: dimensions.size.height,
                                backingScaleFactor: dimensions.backingScaleFactor, minimized: dimensions.minimized)
    }

    private func session(_ context: VMOperationContext, requiring required: VMAccess,
                         operation: AutomationActivity.Operation) throws -> VirtualMachineSessionUI {
        let vm = context.vm
        try context.checkAuthorization()
        guard access(vm).allows(required) else {
            logger.notice("Denied VM interaction")
            throw ControlError(.accessDisabled, "Check the toolbar for paused automation and verify the virtual machine’s permissions and identifier in Security settings.")
        }
        record(operation, from: context.source, for: vm)
        guard let session = automation.sessionManager.session(for: vm), session.controller.state.isRunning else {
            throw ControlError(.invalidState, "The virtual machine must be running.")
        }
        return session
    }

    func input(_ action: VMInput, in context: VMOperationContext, timeout: Double?, token: UUID? = nil,
               observe: InputObservation? = nil, includePNG: Bool = true) async throws -> ScreenResult? {
        let vm = context.vm
        if let observe, !observe.isValid { throw ControlError(.failure, "Invalid observation options.") }
        let session = try session(context, requiring: .control, operation: action.operation)
        guard activeInput.insert(vm.uuid).inserted else {
            throw ControlError(.invalidState, "Another input command is in progress.")
        }
        defer { activeInput.remove(vm.uuid) }
        var gesture = action
        if context.interface == .mcp {
            switch action {
            case .move, .click, .drag:
                guard let current = geometry[ScreenKey(uuid: vm.uuid, interface: .mcp)], current.id == token, current.matches(session) else {
                    throw ControlError(.invalidState, "The display changed or is unavailable. Take another screenshot.")
                }
                gesture = try action.rescaled(from: DisplayGeometry.scaledSize(current.size), to: current.size)
            default: break
            }
        }
        let delivery = try VMInputDelivery(session: session, action: gesture)
        guard let observe else {
            try await delivery.send(timeout: timeout)
            return nil
        }

        try requireScreenAccess(vm)
        guard #available(macOS 14.4, *) else { throw ControlError(.unsupported, "Screen observation requires macOS 14.4 or later.") }
        record(.observeScreen, from: context.source, for: vm)
        return try await withStream(context, session: session, activity: .observing, access: .control) { stream in
            try stream.beginFeedback()
            let start = ContinuousClock.now
            try await delivery.send(timeout: timeout)
            let matched = try await stream.wait(for: observe)
            let media = stream.timeline.samples(from: start, through: .now, count: observe.frames)
            // Use the same rasterization as an ordinary screenshot for pointer
            // coordinates and fingerprints, even when the stream is smaller.
            let final = try await self.captureScreen(context, condition: nil, timeout: 0, includePNG: includePNG, requiring: .control)
            return ScreenResult(image: final.image, data: final.data, timedOut: !matched, media: media)
        }
    }

    /// A status request never initiates capture. Only reuse recent evidence
    /// from a wait on this exact display when there's no live guest connection.
    func readinessSource(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, interface: AutomationInterface) -> AutomationMachine.ReadinessSource? {
        let current = geometry[ScreenKey(uuid: vm.uuid, interface: interface)].flatMap { $0.matches(session) ? $0 : nil }
        if let check = current?.lastVisualCheck, ContinuousClock.now - check.time < .seconds(5) {
            guard check.interactive else { return nil }
            return session.controller.isGuestAppConnected ? .guestApp : .visual
        }
        return session.controller.isGuestAppConnected ? .guestApp : nil
    }

    func pruneScreenHistory() {
        recent = recent.filter { key, capture in
            guard let vm = automation.library.virtualMachines.first(where: { $0.uuid == key.uuid }),
                  let session = automation.sessionManager.session(for: vm) else { return false }
            return capture.display.matches(session) && access(vm).allows(.view)
        }
        geometry = geometry.filter { key, display in
            guard let vm = automation.library.virtualMachines.first(where: { $0.uuid == key.uuid }),
                  let session = automation.sessionManager.session(for: vm) else { return false }
            return display.matches(session) && access(vm).allows(.view)
        }
    }

    private func clearScreenHistory(for id: UUID) {
        recent = recent.filter { $0.key.uuid != id }
        geometry = geometry.filter { $0.key.uuid != id }
    }

    func clearScreenHistory(for interface: AutomationInterface) {
        recent = recent.filter { $0.key.interface != interface }
        geometry = geometry.filter { $0.key.interface != interface }
    }

    /// Validate before starting a machine so a denied wait has no side effects.
    func requireScreenAccess(_ vm: VBVirtualMachine) throws {
        guard access(vm).allows(.view) else {
            throw ControlError(.accessDisabled, "Check the virtual machine’s automation permissions and make sure automation isn’t paused.")
        }
        guard #available(macOS 14.4, *) else {
            throw ControlError(.unsupported, "Window capture requires macOS 14.4 or later.")
        }
        if !DisplayGeometry.supportsMinimizedCapture,
           automation.sessionManager.session(for: vm)?.displayView()?.window?.isMiniaturized == true {
            throw ControlError(.unsupported, "Restore the VM window from the Dock. Minimized capture requires macOS 27 or later.")
        }
    }

    func screen(_ context: VMOperationContext, condition: AutomationRequest.ScreenCondition?, timeout: Double,
                includePNG: Bool) async throws -> ScreenResult {
        try context.checkAuthorization()
        try requireScreenAccess(context.vm)
        record(timeout == 0 ? .screenshot : .waitForScreen, from: context.source, for: context.vm)
        return try await captureScreen(context, condition: condition, timeout: timeout, includePNG: includePNG)
    }

    private func verify(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, geometry: DisplayGeometry) throws {
        try Task.checkCancellation()
        guard access(vm).allows(.view) else { throw ControlError(.accessDisabled, "Access was revoked.") }
        guard geometry.matches(session) else {
            throw ControlError(.invalidState, "The display changed during capture. Try again.")
        }
    }

    @available(macOS 14.4, *)
    private func frame(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, geometry: DisplayGeometry,
                       output: CGSize) async throws -> CGImage {
        guard capturingDisplay.insert(vm.uuid).inserted else {
            throw ControlError(.invalidState, "A screenshot is already in progress.")
        }
        defer { capturingDisplay.remove(vm.uuid) }
        let image = try await VMDisplayCapture.frame(of: session, geometry: geometry, output: output)
        try verify(vm, session: session, geometry: geometry)
        return image
    }

    /// Call directly from the VM window's action handler, before dispatching any
    /// asynchronous work. The returned task controls only this invocation.
    @available(macOS 14.4, *)
    func startUserAction(_ request: VMUserActionRequest) throws -> Task<Void, Error> {
        let session = request.session
        let vm = session.virtualMachine
        guard let identity = session.automationIdentity, let run = session.controller.currentRun else {
            throw ControlError(.invalidState, "The virtual machine must be running.")
        }
        let authorization = try VMUserActionAuthorization(action: request.action, vm: vm, identity: identity, run: run,
                                                        security: security)
        func authorize() throws {
            try authorization.check(in: self.automation.library, currentRun: session.controller.currentRun)
        }
        return try authorization.start(reservations: reservations) {
            let release = try reserveDisplay(vm.uuid)
            do {
                let observation = try beginDialog(in: session, identity: identity, source: .virtualBuddy, control: true,
                                                  languages: request.action.languages, interrupt: authorization.interrupt,
                                                  authorize: authorize)
                return (observation.dialog, {
                    observation.end()
                    release()
                })
            } catch {
                release()
                throw error
            }
        }
    }

    /// External callers always need a live grant, including for actions that
    /// VirtualBuddy can also perform directly at the user's request.
    @available(macOS 14.4, *)
    func withDialogSession<T>(in context: VMOperationContext, languages: [String], control: Bool = false,
                              regions: (CGSize) -> [CGRect] = { [CGRect(origin: .zero, size: $0)] },
                              prepare: () async throws -> Void = {},
                              perform: (DialogSession) async throws -> T) async throws -> T {
        let vm = context.vm
        let required: VMAccess = control ? .control : .view
        func authorize() throws {
            try context.checkAuthorization()
            guard self.access(vm).allows(required) else {
                throw ControlError(.accessDisabled, "Check automation permissions for this VM and make sure automation isn’t paused.")
            }
        }
        try authorize()
        guard let session = automation.sessionManager.session(for: vm), let identity = session.automationIdentity,
              let run = session.controller.currentRun else {
            throw ControlError(.invalidState, "The virtual machine has no active session.")
        }

        // Preparing a paused VM may need to resume it before it has a display.
        let release = try reserveDisplay(vm.uuid)
        defer { release() }
        try await prepare()
        guard session.controller.currentRun === run else {
            throw ControlError(.invalidState, "The virtual machine restarted.")
        }
        let observation = try beginDialog(in: session, identity: identity, source: context.source, control: control,
                                          languages: languages, regions: regions, authorize: authorize)
        defer { observation.end() }
        return try await perform(observation.dialog)
    }

    /// Hold the same locks as screenshots, streams and gestures, including the
    /// gap between recognizing a target and sending input to it.
    private func reserveDisplay(_ id: UUID) throws -> () -> Void {
        try requireIdleDisplay(id)
        waiting.insert(id)
        capturingDisplay.insert(id)
        activeInput.insert(id)
        return {
            self.waiting.remove(id)
            self.capturingDisplay.remove(id)
            self.activeInput.remove(id)
        }
    }

    /// Keep private captures out of both interfaces' screenshot and recording histories.
    @available(macOS 14.4, *)
    private func beginDialog(in session: VirtualMachineSessionUI, identity: AutomationIdentity,
                             source: AutomationActivity.Source, control: Bool, languages: [String],
                             regions: (CGSize) -> [CGRect] = { [CGRect(origin: .zero, size: $0)] },
                             interrupt: @escaping () -> Void = {},
                             authorize: @escaping () throws -> Void) throws -> (dialog: DialogSession, end: () -> Void) {
        let vm = session.virtualMachine
        guard let geometry = DisplayGeometry(session), let run = session.controller.currentRun,
              let window = session.displayView()?.window else {
            throw ControlError(.invalidState, "Open the virtual machine window and wait for the display to appear.")
        }
        var interrupted = false
        func validate() throws {
            try Task.checkCancellation()
            guard !interrupted, self.automation.sessionManager.session(for: vm) === session, geometry.matches(session),
                  session.controller.currentRun === run, case .active = run.phase, window.attachedSheet == nil,
                  !control || session.displayView(requiring: [.pointingDevice]) != nil else {
                throw ControlError(.invalidState, "The display, input devices or user activity interrupted dialog recognition.")
            }
            try authorize()
        }
        try validate()
        func stop() {
            interrupted = true
            interrupt()
        }
        let events: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        let monitor = control ? NSEvent.addLocalMonitorForEvents(matching: events) { event in
            if event.window === window { stop() }
            return event
        } : nil
        guard !control || monitor != nil else {
            throw ControlError(.invalidState, "Couldn’t monitor input in the virtual machine window.")
        }
        let restoreHandler = control ? session.onAutomationInterruption(stop) : nil
        security.recordAutomationRequest(.observeScreen, from: source, for: identity)
        security.setActiveCapture(.observing, for: identity)
        func end() {
            interrupted = true
            if let monitor { NSEvent.removeMonitor(monitor) }
            restoreHandler?()
            self.security.setActiveCapture(nil, for: identity)
        }

        func send(_ input: DialogSession.Input, until deadline: ContinuousClock.Instant) async throws {
            try validate()
            let action = try input.action(on: geometry.size)
            let delivery = try VMInputDelivery(session: session, action: action)
            self.security.recordAutomationRequest(action.operation, from: source, for: identity)
            try await delivery.send(timeout: nil) {
                try validate()
                guard ContinuousClock.now < deadline else {
                    throw ControlError(.timedOut, "Timed out sending input to the guest.")
                }
            }
        }
        let output = DisplayGeometry.scaledSize(geometry.size, limit: 3840)
        let crops = regions(output)
        func read() async throws -> [ScreenText] {
            try validate()
            // Without upscaling, a small window can occupy only the top-left
            // corner of the image. A match there would point to the wrong pixel.
            let image = try await VMDisplayCapture.frame(of: session, geometry: geometry, output: output, validate: validate)
            try validate()
            return try await ScreenTextRecognition.recognize(image, languages: languages, regions: crops)
        }
        var deliver: ((DialogSession.Input, ContinuousClock.Instant) async throws -> Void)?
        if control { deliver = send }
        let dialog = DialogSession(read: read, validate: validate, input: deliver)
        return (dialog, end)
    }

    struct ScreenResult {
        let image: AutomationImage?
        let data: Data?
        let timedOut: Bool
        var media: ScreenMedia?
    }

    /// A nil condition means the first capturable frame. A zero timeout is reserved
    /// for an ordinary screenshot, which fails immediately if capture isn't possible.
    func captureScreen(_ context: VMOperationContext, condition: AutomationRequest.ScreenCondition?, timeout: Double,
                       includePNG: Bool, requiring required: VMAccess = .view) async throws -> ScreenResult {
        let vm = context.vm
        guard #available(macOS 14.4, *) else {
            throw ControlError(.unsupported, "Window capture requires macOS 14.4 or later.")
        }
        guard let session = automation.sessionManager.session(for: vm), case .running(let machine) = session.controller.state else {
            throw ControlError(.invalidState, "The virtual machine must be running.")
        }
        guard timeout == 0 || waiting.insert(vm.uuid).inserted else {
            throw ControlError(.invalidState, "A screen wait is already in progress.")
        }
        defer { if timeout > 0 { waiting.remove(vm.uuid) } }

        let key = ScreenKey(uuid: vm.uuid, interface: context.interface)
        let deadline = ContinuousClock.now + .seconds(timeout)
        var tracker: ScreenWaitTracker
        switch condition {
        case nil: tracker = ScreenWaitTracker(.display)
        case .interactive: tracker = ScreenWaitTracker(.interactive)
        case .stable: tracker = ScreenWaitTracker(.stable)
        case .changed(nil): tracker = ScreenWaitTracker(.changed(nil))
        case .changed(let token?):
            guard let current = geometry[key], current.matches(session),
                  let baseline = current.history.lookup(token) else {
                throw ControlError(.invalidState, "The fingerprint is unavailable. Take a new screenshot.")
            }
            tracker = ScreenWaitTracker(.changed(baseline))
        }

        func validate() throws {
            try context.checkAuthorization()
            guard access(vm).allows(required) else { throw ControlError(.accessDisabled, "Access was revoked.") }
            guard case .running(let live) = session.controller.state, live === machine,
                  automation.sessionManager.session(for: vm) === session else {
                throw ControlError(.invalidState, "The virtual machine stopped or paused during the wait.")
            }
        }

        var display = geometry[key]
        while true {
            try validate()
            if display?.matches(session) != true {
                tracker.reset()
                display = DisplayGeometry(session)
            }
            if let display {
                do {
                    if let result = try await sample(vm, session: session, display: display, key: key,
                                                     includePNG: includePNG, tracker: &tracker, deadline: deadline, validate: validate) {
                        return result
                    }
                } catch let error as ControlError where error.code == .invalidState && timeout > 0 {
                    // A resize or another capture may interrupt one sample during boot.
                    try validate()
                }
            } else if timeout == 0 {
                throw ControlError(.invalidState, "Open the virtual machine window and wait for the display to appear.")
            }
            guard ContinuousClock.now < deadline else { return ScreenResult(image: nil, data: nil, timedOut: true) }
            let interval: Duration = condition == .interactive ? .milliseconds(400) : .milliseconds(250)
            try await Task.sleep(until: min(deadline, .now + interval), clock: .continuous)
        }
    }

    @available(macOS 14.4, *)
    private func sample(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, display: DisplayGeometry,
                        key: ScreenKey, includePNG: Bool, tracker: inout ScreenWaitTracker, deadline: ContinuousClock.Instant,
                        validate: () throws -> Void) async throws -> ScreenResult? {
        // Keep startup probes small. Change and stability checks use the same
        // rasterization as the original screenshot so downscaling can't trigger them.
        if case .interactive = tracker.goal, !session.controller.isGuestAppConnected, ContinuousClock.now < deadline {
            let size = DisplayGeometry.scaledSize(display.size, limit: 320)
            let probe = try await frame(vm, session: session, geometry: display, output: size)
            let observation = try await ScreenObservation.analyze(probe)
            try validate()
            guard tracker.matches(observation, connected: session.controller.isGuestAppConnected)
                    || ContinuousClock.now >= deadline else { return nil }
        }

        // Recheck the actual frame we will send. It can differ from the probe.
        let output = key.interface == .mcp ? DisplayGeometry.scaledSize(display.size) : display.size
        let image = try await frame(vm, session: session, geometry: display, output: output)
        let observation = try await ScreenObservation.analyze(image)
        let matched = tracker.matches(observation, connected: session.controller.isGuestAppConnected)
        guard matched || ContinuousClock.now >= deadline else { return nil }
        let data = includePNG ? try await VMDisplayCapture.encode(image) : nil
        try validate()
        try verify(vm, session: session, geometry: display)
        if key.interface == .mcp, let data, data.count > AutomationImage.byteLimit {
            throw ControlError(.unsupported, "The screenshot is too large.")
        }

        // An overlapping screenshot may already have published this geometry.
        let current = geometry[key].flatMap { $0.matches(session) ? $0 : nil } ?? display
        if case .interactive = tracker.goal {
            current.lastVisualCheck = (matched, .now)
        } else if !observation.isCandidate {
            current.lastVisualCheck = (false, .now)
        } else if current.lastVisualCheck?.interactive == false {
            current.lastVisualCheck = nil
        }
        geometry[key] = current
        let metadata = AutomationImage(width: image.width, height: image.height, geometry: current.id,
                                       fingerprint: current.history.insert(observation), byteCount: data?.count ?? 0)
        return ScreenResult(image: metadata, data: data, timedOut: !matched)
    }
}

extension VMInteractionService {
    /// The original connection owns capture, encoding and delivery. A second command
    /// can ask it to finish early without acquiring the display or receiving any video.
    @MainActor
    final class FileRecording {
        var finishRequested = false
        private lazy var start = ContinuousClock.now
        let snapshots = ScreenRecording.SnapshotQueue()

        @available(macOS 14.4, *)
        func sample(_ index: Int, stream: ScreenStream, duration: Int, fps: Int) async throws -> CIImage? {
            let target = start + .seconds(Double(index) / Double(fps))
            if index == duration * fps {
                try await stream.wait(until: target)
                return nil
            }
            guard !finishRequested || index == 0 else { return nil }
            guard ContinuousClock.now - target < .seconds(2) else {
                throw ControlError(.invalidState, "Recording fell behind the display. Try a lower frame rate.")
            }
            guard stream.usesSnapshots else {
                try await stream.wait(until: target)
                guard !finishRequested || index == 0 else { return nil }
                return try await stream.videoImage()
            }

            let image = try await snapshots.next(index: index, count: duration * fps) { [weak self, start] slot in
                let deadline = start + .seconds(Double(slot) / Double(fps))
                try await Task.sleep(until: deadline, clock: .continuous)
                guard slot == 0 || (self?.finishRequested == false && .now - deadline < .seconds(1) / fps) else {
                    return nil
                }
                return try await stream.videoImage()
            }
            try stream.check()
            return image
        }
    }

    func recordToFile(_ recording: FileRecording, duration: Int, fps: Int, showCursor: Bool, in context: VMOperationContext,
                      started: () async -> Void) async throws -> ControlRecording {
        guard ControlRecording.durationRange.contains(duration), ControlRecording.frameRate.contains(fps) else {
            throw ControlError(.failure, "Invalid recording duration or frame rate.")
        }
        let vm = context.vm
        try requireScreenAccess(vm)
        guard #available(macOS 14.4, *) else { throw ControlError(.unsupported, "Screen capture requires macOS 14.4 or later.") }
        let session = try session(context, requiring: .view, operation: .recordScreen)
        return try await withStream(context, session: session, activity: .recording, access: .view,
                                    fileFPS: fps, showCursor: showCursor) { stream in
            fileRecordings[vm.uuid] = recording
            defer {
                recording.snapshots.cancel()
                fileRecordings[vm.uuid] = nil
            }
            await started()
            return try await ScreenRecording.write(size: stream.timeline.size, fps: fps, fileDuration: duration) { index in
                try await recording.sample(index, stream: stream, duration: duration, fps: fps)
            }
        }
    }

    func isRecordingToFile(_ vm: VBVirtualMachine) -> Bool {
        fileRecordings[vm.uuid]?.finishRequested == false
    }

    func finishRecording(in context: VMOperationContext) throws {
        try context.checkAuthorization()
        try requireScreenAccess(context.vm)
        guard let recording = fileRecordings[context.vm.uuid] else {
            throw ControlError(.invalidState, "There’s no file recording in progress for this virtual machine.")
        }
        recording.finishRequested = true
    }

    func capture(_ request: ScreenCaptureRequest, showCursor: Bool? = nil, in context: VMOperationContext) async throws -> ScreenResult {
        let vm = context.vm
        guard request.isValid else { throw ControlError(.failure, "Invalid duration or frame rate.") }
        try requireScreenAccess(vm)
        guard #available(macOS 14.4, *) else { throw ControlError(.unsupported, "Screen capture requires macOS 14.4 or later.") }
        let operation: AutomationActivity.Operation = switch request {
        case .record: .recordScreen
        case .observe: .observeScreen
        }
        let session = try session(context, requiring: .view, operation: operation)
        let key = ScreenKey(uuid: vm.uuid, interface: context.interface)
        let media: ScreenMedia
        switch request {
        case .observe(let duration, let fps, true):
            guard let capture = recent[key], capture.display.matches(session), .now - capture.end < .seconds(5),
                  let history = capture.timeline.samples(from: capture.end - .seconds(duration), through: capture.end,
                                                         count: duration * fps, fps: fps) else {
                throw ControlError(.invalidState, "No recent frames. Start a new observation.")
            }
            media = history
        case .observe(let duration, let fps, false):
            media = try await withStream(context, session: session, activity: .observing, access: .view) { stream in
                let start = ContinuousClock.now
                let end = start + .seconds(duration)
                try await stream.wait(until: end)
                guard let samples = stream.timeline.samples(from: start, through: end, count: duration * fps, fps: fps) else {
                    throw ControlError(.invalidState, "No frames available.")
                }
                return samples
            }
        case .record(let duration, let fps):
            let (frames, size) = try await withStream(context, session: session, activity: .recording, access: .view,
                                                      showCursor: showCursor) { stream in
                let start = ContinuousClock.now
                var frames = [StreamFrame]()
                var byteCount = 0
                for index in 0..<(duration * fps) {
                    let frame = try stream.current()
                    byteCount += frame.jpeg.count
                    guard byteCount <= 64 * 1024 * 1024 else { throw ControlError(.unsupported, "Try a shorter recording.") }
                    frames.append(frame)
                    let next = start + .seconds(Double(index + 1) / Double(fps))
                    try await stream.wait(until: next)
                }
                return (frames, stream.timeline.size)
            }
            media = try await ScreenRecording.encode(frames, size: size, fps: fps)
        }
        try context.checkAuthorization()
        try requireScreenAccess(vm)
        _ = try media.validatedByteCount()
        return ScreenResult(image: nil, data: nil, timedOut: false, media: media)
    }

    @available(macOS 14.4, *)
    private func withStream<T>(_ context: VMOperationContext, session: VirtualMachineSessionUI,
                               activity: SecuritySettingsSession.ScreenCapture, access required: VMAccess,
                               fileFPS: Int? = nil, showCursor: Bool? = nil,
                               perform: (ScreenStream) async throws -> T) async throws -> T {
        let vm = context.vm
        guard case .running(let machine) = session.controller.state, let display = DisplayGeometry(session),
              let identity = session.automationIdentity else {
            throw ControlError(.invalidState, "Open the virtual machine window and wait for the display to appear.")
        }
        guard waiting.insert(vm.uuid).inserted else { throw ControlError(.invalidState, "A screen wait or capture is already in progress.") }
        defer {
            security.setActiveCapture(nil, for: identity)
            waiting.remove(vm.uuid)
        }
        let stream = try await ScreenStream(session: session, display: display, fileFPS: fileFPS) { [self] in
            try context.checkAuthorization()
            guard access(vm).allows(required) else { throw ControlError(.accessDisabled, "Access was revoked.") }
            guard case .running(let live) = session.controller.state, live === machine,
                  automation.sessionManager.session(for: vm) === session, display.matches(session) else {
                throw ControlError(.invalidState, "The display changed during capture. Try again.")
            }
        }
        security.setActiveCapture(activity, for: identity)
        let cursor = showCursor.flatMap { RecordingCursor.install(in: session.displayView(), visible: $0) }
        defer {
            stream.stop()
            cursor?.restore()
        }
        try await stream.start()
        try context.checkAuthorization()
        let value = try await perform(stream)
        try context.checkAuthorization()
        try stream.check()
        let key = ScreenKey(uuid: vm.uuid, interface: context.interface)
        // File recordings never retain a JPEG history or pin video buffers for replay.
        guard !stream.timeline.frames.isEmpty else {
            recent[key] = nil
            return value
        }
        let capture = RecentCapture(display: display, timeline: stream.timeline, end: .now)
        recent[key] = capture
        // Only retain the compressed frames briefly. Capture stops immediately.
        Task { [weak self, id = capture.id] in
            try? await Task.sleep(for: .seconds(5))
            if self?.recent[key]?.id == id { self?.recent[key] = nil }
        }
        return value
    }
}
