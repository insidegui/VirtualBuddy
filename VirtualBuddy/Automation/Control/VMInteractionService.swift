import AppKit
import OSLog
import VirtualCore
import VirtualUI
import Virtualization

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
    private let minimized: Bool

    init?(_ session: VirtualMachineSessionUI, allowMinimized: Bool = false) {
        guard let view = session.displayView(), let window = view.window,
              window.isMiniaturized ? allowMinimized : window.isVisible,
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

    nonisolated static func scaledSize(_ size: CGSize, limit: CGFloat = 1600) -> CGSize {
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

/// The single owner of display and input work for both automation interfaces.
@MainActor
final class VMInteractionService {
    let automation: VMAutomationService
    let security: SecuritySettingsSession
    private let logger = Logger(for: VMInteractionService.self)
    private var activeInput = Set<UUID>()
    private var capturingDisplay = Set<UUID>()
    private var waiting = Set<UUID>()

    // vbctl uses native pixels, MCP uses scaled pixels. Never compare across
    // rasterizations or let one interface evict the other’s fingerprints.
    enum Interface {
        case commandLine, mcp

        init(_ source: AutomationActivity.Source) {
            switch source {
            case .mcp: self = .mcp
            case .commandLine: self = .commandLine
            }
        }
    }

    private struct ScreenKey: Hashable {
        let uuid: UUID
        let interface: Interface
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
    }

    func access(_ vm: VBVirtualMachine) -> VMAccess {
        guard !automation.library.hasIdentifierConflict(vm), let identity = try? AutomationIdentity(vm) else { return .off }
        if let session = automation.sessionManager.session(for: vm),
           session.automationIdentity != identity { return .off }
        return security.effectiveAccess(for: identity)
    }

    /// Recheck the original machine even if "booted" changes while a command is in flight.
    func permissionCheck(for request: ControlRequest) -> ControlServer.PermissionCheck {
        let target: String
        let required: VMAccess
        switch request.command {
        case .input(let vm, _, _, _), .stop(let vm, _, _, true):
            target = vm
            required = .control
        case .start(let vm, let options) where options.waitsForScreen:
            target = vm
            required = .view
        case .screenshot(let vm, _), .waitForScreen(let vm, _, _), .capture(let vm, _):
            target = vm
            required = .view
        default: return { true }
        }
        guard let vm = try? automation.virtualMachine(matching: target) else { return { false } }
        return { [self] in
            guard let current = automation.library.virtualMachines.first(where: { $0.id == vm.id }),
                  current.uuid == vm.uuid else { return false }
            return access(current).allows(required)
        }
    }

    func record(_ operation: AutomationActivity.Operation, from source: AutomationActivity.Source, for vm: VBVirtualMachine) {
        guard let identity = try? AutomationIdentity(vm) else { return }
        security.recordAutomationRequest(operation, from: source, for: identity)
    }

    private func session(_ vm: VBVirtualMachine, requiring required: VMAccess, operation: AutomationActivity.Operation,
                         source: AutomationActivity.Source) throws -> VirtualMachineSessionUI {
        try Task.checkCancellation()
        guard access(vm).allows(required) else {
            logger.notice("Denied VM interaction")
            throw ControlError(.accessDisabled, "Check the toolbar for paused automation and verify the virtual machine’s permissions and identifier in Security settings.")
        }
        record(operation, from: source, for: vm)
        guard let session = automation.sessionManager.session(for: vm), session.controller.state.isRunning else {
            throw ControlError(.invalidState, "The virtual machine must be running.")
        }
        return session
    }

    func input(_ action: VMInput, to vm: VBVirtualMachine, timeout: Double?,
               source: AutomationActivity.Source = .commandLine, token: UUID? = nil,
               observe: InputObservation? = nil, includePNG: Bool = true) async throws -> ScreenResult? {
        if let observe, !observe.isValid { throw ControlError(.failure, "Invalid observation options.") }
        let session = try session(vm, requiring: .control, operation: action.operation, source: source)
        guard activeInput.insert(vm.uuid).inserted else {
            throw ControlError(.invalidState, "Another input command is in progress.")
        }
        defer { activeInput.remove(vm.uuid) }
        var gesture = action
        if case .mcp = source {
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

        let interface = Interface(source)
        try requireScreenAccess(vm)
        guard #available(macOS 14.4, *) else { throw ControlError(.unsupported, "Screen observation requires macOS 14.4 or later.") }
        record(.observeScreen, from: source, for: vm)
        return try await withStream(vm, session: session, interface: interface, activity: .observing, access: .control) { stream in
            try stream.beginFeedback()
            let start = ContinuousClock.now
            try await delivery.send(timeout: timeout)
            let matched = try await stream.wait(for: observe)
            let media = stream.timeline.samples(from: start, through: .now, count: observe.frames)
            // Use the same rasterization as an ordinary screenshot for pointer
            // coordinates and fingerprints, even when the stream is smaller.
            let final = try await self.screen(vm, condition: nil, timeout: 0, interface: interface, includePNG: includePNG) {
                self.access(vm).allows(.control)
            }
            return ScreenResult(image: final.image, data: final.data, timedOut: !matched, media: media)
        }
    }

    /// A status request never initiates capture. Only reuse recent evidence
    /// from a wait on this exact display when there's no live guest connection.
    func readinessSource(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, interface: Interface) -> AutomationMachine.ReadinessSource? {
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

    func clearScreenHistory(for interface: Interface) {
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
    }

    func commandLineScreen(_ vm: VBVirtualMachine, condition: AutomationRequest.ScreenCondition?, timeout: Double,
                           includePNG: Bool) async throws -> ControlScreen {
        try requireScreenAccess(vm)
        record(timeout == 0 ? .screenshot : .waitForScreen, from: .commandLine, for: vm)
        let result = try await screen(vm, condition: condition, timeout: timeout, interface: .commandLine, includePNG: includePNG) {
            self.access(vm).allows(.view)
        }
        return try commandLineResult(result, for: vm)
    }

    func commandLineResult(_ result: ScreenResult, for vm: VBVirtualMachine) throws -> ControlScreen {
        guard let session = automation.sessionManager.session(for: vm) else {
            throw ControlError(.invalidState, "The virtual machine stopped during capture.")
        }
        let hasDisplay = result.image != nil || result.media != nil
        let source = hasDisplay ? readinessSource(vm, session: session, interface: .commandLine) : nil
        let readiness: AutomationMachine.Readiness
        if source != nil { readiness = .interactive }
        else if hasDisplay { readiness = .display }
        else { readiness = .running }
        return ControlScreen(width: result.image?.width, height: result.image?.height, fingerprint: result.image?.fingerprint,
                             timedOut: result.timedOut, guestAppConnected: session.controller.isGuestAppConnected,
                             readiness: readiness, readinessSource: source, png: result.data, media: result.media)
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

    /// Hold the same reservations used by screenshots, streams and gestures across
    /// the entire observation, including the gap between matching and clicking.
    @available(macOS 14.4, *)
    func withDialogSession<T>(for vm: VBVirtualMachine, languages: [String], control: Bool = false,
                              regions: (CGSize) -> [CGRect] = { [CGRect(origin: .zero, size: $0)] },
                              allowMinimized: Bool = false, prepare: () async throws -> Void = {},
                              perform: (DialogSession) async throws -> T) async throws -> T {
        let required: VMAccess = control ? .control : .view
        guard access(vm).allows(required) else {
            throw ControlError(.accessDisabled, "Check automation permissions for this VM and make sure automation isn’t paused.")
        }
        guard let session = automation.sessionManager.session(for: vm), let identity = session.automationIdentity else {
            throw ControlError(.invalidState, "The virtual machine has no active session.")
        }
        let id = vm.uuid
        guard !waiting.contains(id), !capturingDisplay.contains(id), !activeInput.contains(id) else {
            throw ControlError(.invalidState, "Another screen observation or input command is in progress.")
        }
        waiting.insert(id)
        capturingDisplay.insert(id)
        if control { activeInput.insert(id) }
        defer {
            waiting.remove(id)
            capturingDisplay.remove(id)
            if control { activeInput.remove(id) }
        }

        try Task.checkCancellation()
        try await prepare()
        guard let geometry = DisplayGeometry(session, allowMinimized: allowMinimized),
              let window = session.displayView()?.window else {
            throw ControlError(.invalidState, "Open the virtual machine window and wait for the display to appear.")
        }
        var interrupted = false
        func validate() throws {
            try Task.checkCancellation()
            guard self.access(vm).allows(required) else { throw ControlError(.accessDisabled, "Access was revoked.") }
            guard !interrupted, self.automation.sessionManager.session(for: vm) === session, geometry.matches(session),
                  case .active = session.controller.currentRun?.phase, window.attachedSheet == nil,
                  !control || session.displayView(requiring: [.pointingDevice]) != nil else {
                throw ControlError(.invalidState, "The display, input devices or user activity interrupted dialog recognition.")
            }
        }
        try validate()
        let events: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown,
                                             .otherMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel]
        let monitor = control ? NSEvent.addLocalMonitorForEvents(matching: events) { event in
            if event.window === window { interrupted = true }
            return event
        } : nil
        if control { session.onAutomationInterruption { interrupted = true } }
        record(.observeScreen, from: .commandLine, for: vm)
        security.setActiveCapture(.observing, for: identity)
        defer {
            interrupted = true
            if let monitor { NSEvent.removeMonitor(monitor) }
            if control { session.onAutomationInterruption(nil) }
            security.setActiveCapture(nil, for: identity)
        }

        func click(_ point: CGPoint) async throws {
            try validate()
            let pixel = VMInput.Pixel(x: Int(point.x * geometry.size.width), y: Int(point.y * geometry.size.height))
            let action = VMInput.click(pixel, button: .left, count: 1, modifiers: [])
            let delivery = try VMInputDelivery(session: session, action: action)
            self.record(.click, from: .commandLine, for: vm)
            try await delivery.send(timeout: nil)
        }
        let output = DisplayGeometry.scaledSize(geometry.size, limit: 3840)
        let crops = regions(output)
        func read() async throws -> [ScreenText] {
            // Without upscaling, a small window can occupy only the top-left
            // corner of the image. A match there would point to the wrong pixel.
            let image = try await VMDisplayCapture.frame(of: session, geometry: geometry, output: output, scalesToFit: true)
            try validate()
            return try await ScreenTextRecognition.recognize(image, languages: languages, regions: crops)
        }
        var deliver: ((CGPoint) async throws -> Void)?
        if control { deliver = click }
        let dialog = DialogSession(read: read, validate: validate, click: deliver)
        return try await perform(dialog)
    }

    struct ScreenResult {
        let image: AutomationImage?
        let data: Data?
        let timedOut: Bool
        var media: ScreenMedia?
    }

    /// A nil condition means the first capturable frame. A zero timeout is reserved
    /// for an ordinary screenshot, which fails immediately if capture isn't possible.
    func screen(_ vm: VBVirtualMachine, condition: AutomationRequest.ScreenCondition?, timeout: Double,
                interface: Interface, includePNG: Bool, authorized: () -> Bool) async throws -> ScreenResult {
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

        let key = ScreenKey(uuid: vm.uuid, interface: interface)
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
            try Task.checkCancellation()
            guard authorized() else { throw ControlError(.accessDisabled, "Access was revoked.") }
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
    func capture(_ request: ScreenCaptureRequest, of vm: VBVirtualMachine, from source: AutomationActivity.Source) async throws -> ScreenResult {
        guard request.isValid else { throw ControlError(.failure, "Invalid duration or frame rate.") }
        try requireScreenAccess(vm)
        guard #available(macOS 14.4, *) else { throw ControlError(.unsupported, "Screen capture requires macOS 14.4 or later.") }
        let operation: AutomationActivity.Operation = switch request {
        case .record: .recordScreen
        case .observe: .observeScreen
        }
        let session = try session(vm, requiring: .view, operation: operation, source: source)
        let interface = Interface(source)
        let key = ScreenKey(uuid: vm.uuid, interface: interface)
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
            media = try await withStream(vm, session: session, interface: interface, activity: .observing, access: .view) { stream in
                let start = ContinuousClock.now
                let end = start + .seconds(duration)
                try await stream.wait(until: end)
                guard let samples = stream.timeline.samples(from: start, through: end, count: duration * fps, fps: fps) else {
                    throw ControlError(.invalidState, "No frames available.")
                }
                return samples
            }
        case .record(let duration, let fps):
            let (frames, size) = try await withStream(vm, session: session, interface: interface, activity: .recording, access: .view) { stream in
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
        try Task.checkCancellation()
        try requireScreenAccess(vm)
        _ = try media.validatedByteCount()
        return ScreenResult(image: nil, data: nil, timedOut: false, media: media)
    }

    @available(macOS 14.4, *)
    private func withStream<T>(_ vm: VBVirtualMachine, session: VirtualMachineSessionUI, interface: Interface,
                               activity: SecuritySettingsSession.ScreenCapture, access required: VMAccess,
                               perform: (ScreenStream) async throws -> T) async throws -> T {
        guard case .running(let machine) = session.controller.state, let display = DisplayGeometry(session),
              let identity = session.automationIdentity else {
            throw ControlError(.invalidState, "Open the virtual machine window and wait for the display to appear.")
        }
        guard waiting.insert(vm.uuid).inserted else { throw ControlError(.invalidState, "A screen wait or capture is already in progress.") }
        defer {
            security.setActiveCapture(nil, for: identity)
            waiting.remove(vm.uuid)
        }
        let stream = try await ScreenStream(session: session, display: display) { [self] in
            guard access(vm).allows(required) else { throw ControlError(.accessDisabled, "Access was revoked.") }
            guard case .running(let live) = session.controller.state, live === machine,
                  automation.sessionManager.session(for: vm) === session, display.matches(session) else {
                throw ControlError(.invalidState, "The display changed during capture. Try again.")
            }
        }
        security.setActiveCapture(activity, for: identity)
        defer { stream.stop() }
        try await stream.start()
        let value = try await perform(stream)
        try stream.check()
        let key = ScreenKey(uuid: vm.uuid, interface: interface)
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
