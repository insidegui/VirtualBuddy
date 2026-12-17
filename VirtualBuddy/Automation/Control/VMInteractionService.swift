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

    nonisolated static func scaledSize(_ size: CGSize) -> CGSize {
        let scale = min(1, 1600 / max(size.width, size.height))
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
    private var capturingDisplay = false
    private var geometry = [UUID: DisplayGeometry]()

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
        case .screenshot(let vm):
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
            throw ControlError(.accessDisabled, "Check whether automation is paused in the VM toolbar and verify this VM’s permission and identifier in Settings → Security.")
        }
        record(operation, from: source, for: vm)
        guard let session = automation.sessionManager.session(for: vm), session.controller.state.isRunning else {
            throw ControlError(.invalidState, "The VM must be running.")
        }
        return session
    }

    func input(_ action: VMInput, to vm: VBVirtualMachine, timeout: Double?,
               source: AutomationActivity.Source = .commandLine, token: UUID? = nil) async throws {
        let session = try session(vm, requiring: .control, operation: action.operation, source: source)
        guard activeInput.insert(vm.uuid).inserted else {
            throw ControlError(.invalidState, "Another input command is in progress for this VM.")
        }
        defer { activeInput.remove(vm.uuid) }
        var gesture = action
        if case .mcp = source {
            switch action {
            case .move, .click, .drag:
                guard let current = geometry[vm.uuid], current.id == token, current.matches(session) else {
                    throw ControlError(.invalidState, "The display changed or is unavailable. Take another screenshot.")
                }
                gesture = try action.rescaled(from: DisplayGeometry.scaledSize(current.size), to: current.size)
            default: break
            }
        }
        logger.debug("Delivering VM input")
        try await VMInputDelivery(session: session, action: gesture).send(timeout: timeout)
    }

    func capture(_ vm: VBVirtualMachine, source: AutomationActivity.Source = .commandLine) async throws -> (data: Data, image: AutomationImage) {
        let session = try session(vm, requiring: .view, operation: .screenshot, source: source)
        let scaled = source != .commandLine
        guard #available(macOS 14.4, *) else {
            throw ControlError(.unsupported, "Capturing a VM window requires macOS 14.4 or later.")
        }
        guard !capturingDisplay else { throw ControlError(.invalidState, "A screenshot is already in progress.") }
        capturingDisplay = true
        defer { capturingDisplay = false }
        let current: DisplayGeometry
        if let previous = geometry[vm.uuid], previous.matches(session) {
            current = previous
        } else if let updated = DisplayGeometry(session) {
            current = updated
        } else {
            throw ControlError(.invalidState, "Open the VM window and make sure its display is ready and not minimized.")
        }

        logger.debug("Capturing VM display")
        let output = scaled ? DisplayGeometry.scaledSize(current.size) : current.size
        let data = try await VMDisplayCapture.screenshot(of: session, geometry: current, output: output)
        try Task.checkCancellation()
        guard access(vm).allows(.view), current.matches(session) else {
            throw ControlError(.invalidState, "Access or display geometry changed during capture.")
        }
        if scaled {
            guard data.count <= AutomationImage.byteLimit else { throw ControlError(.unsupported, "The screenshot is too large.") }
            geometry[vm.uuid] = current
        }
        return (data, AutomationImage(width: Int(output.width), height: Int(output.height), geometry: current.id, byteCount: data.count))
    }
}
