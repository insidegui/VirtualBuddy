import Foundation
import VirtualCore
import VirtualUI
import VirtualWormhole

extension VMAutomationService {
    /// Host-only facts. Each interface decides which fields to disclose.
    struct Status {
        let baseUUID: UUID?
        let reservationExpiry: Date?
        let state: String
        let detail: String?
        let isRunningOrPaused: Bool
        let guest: GuestAppConnectionStatus?
        let cachedReport: VBGuestSystemInformation?
        var cachedSystem: GuestSystemInformation? { cachedReport?.information }
        let liveSystem: GuestSystemInformation?
        let supportsDebugging: Bool?
        let clipboardSharingEnabled: Bool
    }

    func status(of vm: VBVirtualMachine, interface: AutomationInterface) -> Status {
        let controller = controller(for: vm)
        let state = controller?.state.controlName
            ?? (vm.needsInstall ? "not-installed" : vm.savedSession == nil ? "stopped" : "saved")
        // The CLI also reports controllers outside a window. Guest information
        // for MCP must come from the session whose automation identity was checked.
        let session = interface == .mcp ? sessionManager.session(for: vm)?.controller : controller
        let active = session.map { $0.state.isRunning || $0.state.isPaused } ?? false
        let guest = session?.state.isRunning == true ? session?.debugGuestSession : nil
        return Status(baseUUID: vm.baseImageReference?.id, reservationExpiry: library.reservations.expiration(of: vm),
                      state: state, detail: controller?.state.controlDetail, isRunningOrPaused: active,
                      guest: active ? session?.guestAppConnectionStatus : nil,
                      cachedReport: session?.latestGuestSystemInformation ?? vm.guestSystemInformation,
                      liveSystem: session?.isGuestAppConnected == true ? guest?.currentSystemInformation : nil,
                      supportsDebugging: guest?.supportsDebugging,
                      clipboardSharingEnabled: session?.clipboardSharingEnabled ?? vm.clipboardSharingEnabled)
    }
}

extension VMInteractionService {
    struct DisplayStatus {
        let ready: Bool
        let guestAppConnected: Bool
        let readiness: AutomationMachine.Readiness
        let source: AutomationMachine.ReadinessSource?
    }

    /// CLI screen replies describe the capture. MCP status describes the live
    /// display, including when a wait timed out without returning an image.
    func displayStatus(of vm: VBVirtualMachine, interface: AutomationInterface, capture: ScreenResult? = nil) -> DisplayStatus {
        let session = automation.sessionManager.session(for: vm)
        let running = session?.controller.state.isRunning == true
        let ready: Bool
        if let capture {
            ready = capture.image != nil || capture.media != nil
        } else {
            ready = session.flatMap { DisplayGeometry($0) } != nil
        }
        let source = ready ? session.flatMap { readinessSource(vm, session: $0, interface: interface) } : nil
        let readiness: AutomationMachine.Readiness
        if source != nil { readiness = .interactive }
        else if ready { readiness = .display }
        else if running || capture != nil { readiness = .running }
        else { readiness = .unavailable }
        return DisplayStatus(ready: ready, guestAppConnected: (running || capture != nil) && session?.controller.isGuestAppConnected == true,
                             readiness: readiness, source: source)
    }
}

extension VMState {
    /// The state as scripts see it.
    var controlName: String {
        switch self {
        case .idle, .stopped: "stopped"
        case .starting, .resizingDisk: "starting"
        case .running: "running"
        case .paused: "paused"
        case .saving: "saving"
        case .restoring: "restoring"
        case .saved: "saved"
        case .recoveryRequired: "recovery-required"
        }
    }

    var controlDetail: String? {
        switch self {
        case .starting(let message), .resizingDisk(let message): message
        case .saving(_, let phase), .restoring(_, let phase): phase.title
        case .stopped(let error): error?.localizedDescription
        case .recoveryRequired(let issue): issue.explanation
        case .idle, .running, .paused, .saved: nil
        }
    }

    /// The state as it reads in a sentence: "… is stopped".
    var controlDescription: String {
        switch self {
        case .idle, .stopped: "stopped"
        case .starting, .resizingDisk: "starting up"
        case .running: "running"
        case .paused: "paused"
        case .saving: "saving its state"
        case .restoring: "restoring its saved state"
        case .saved: "stopped with a saved state"
        case .recoveryRequired: "stopped with a saved state that needs attention"
        }
    }
}
