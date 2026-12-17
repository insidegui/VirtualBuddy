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

    init?(_ session: VirtualMachineSessionUI) {
        guard let view = session.displayView(), let window = view.window, window.isVisible, !window.isMiniaturized,
              !view.bounds.isEmpty, let display = view.virtualMachine?.graphicsDevices.first?.displays.first,
              display.sizeInPixels.width > 0, display.sizeInPixels.height > 0 else { return nil }
        self.view = view
        self.display = display
        self.window = window
        size = display.sizeInPixels
        frame = view.convert(view.bounds, to: nil)
    }

    func matches(_ session: VirtualMachineSessionUI) -> Bool {
        guard let view, let display, let window else { return false }
        return session.displayView() === view && view.window === window && window.isVisible && !window.isMiniaturized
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
    enum Interface { case commandLine, mcp }

    private struct ScreenKey: Hashable {
        let uuid: UUID
        let interface: Interface
    }
    private var geometry = [ScreenKey: DisplayGeometry]()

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

    func permits(_ request: ControlRequest) -> Bool {
        let target: String
        let required: VMAccess
        switch request.command {
        case .input(let vm, _):
            target = vm
            required = .control
        case .start(let vm, let options) where options.waitsForScreen:
            target = vm
            required = .view
        case .screenshot(let vm, _), .waitForScreen(let vm, _, _):
            target = vm
            required = .view
        default: return true
        }
        guard let vm = try? automation.virtualMachine(matching: target) else { return false }
        return access(vm).allows(required)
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
               source: AutomationActivity.Source = .commandLine, token: UUID? = nil) async throws {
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
        logger.debug("Delivering VM input")
        try await VMInputDelivery(session: session, action: gesture).send(timeout: timeout)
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
        geometry = geometry.filter { key, display in
            guard let vm = automation.library.virtualMachines.first(where: { $0.uuid == key.uuid }),
                  let session = automation.sessionManager.session(for: vm) else { return false }
            return display.matches(session) && access(vm).allows(.view)
        }
    }

    func clearScreenHistory(for interface: Interface) {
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
        guard let session = automation.sessionManager.session(for: vm) else {
            throw ControlError(.invalidState, "The virtual machine stopped during capture.")
        }
        let source = result.image == nil ? nil : readinessSource(vm, session: session, interface: .commandLine)
        let readiness: AutomationMachine.Readiness
        if source != nil { readiness = .interactive }
        else if result.image != nil { readiness = .display }
        else { readiness = .running }
        return ControlScreen(width: result.image?.width, height: result.image?.height, fingerprint: result.image?.fingerprint,
                             timedOut: result.timedOut, guestAppConnected: session.controller.isGuestAppConnected,
                             readiness: readiness, readinessSource: source, png: result.data)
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

    struct ScreenResult {
        let image: AutomationImage?
        let data: Data?
        let timedOut: Bool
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
