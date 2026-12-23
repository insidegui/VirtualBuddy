import VirtualCore

enum AutomationInterface {
    case commandLine, mcp
}

/// Bound by the host after resolving the target and authenticating the caller.
/// The listener also cancels the task on disconnect or a change of policy.
@MainActor
struct VMOperationContext {
    let vm: VBVirtualMachine
    let interface: AutomationInterface
    let source: AutomationActivity.Source
    let isAuthorized: @MainActor () -> Bool

    /// Activity metadata describes an external request. It never selects its authority.
    init(vm: VBVirtualMachine, interface: AutomationInterface, clientName: String? = nil,
         isAuthorized: @escaping @MainActor () -> Bool) {
        self.vm = vm
        self.interface = interface
        self.isAuthorized = isAuthorized
        self.source = switch interface {
        case .commandLine: .commandLine
        case .mcp: .mcp(clientName: clientName)
        }
    }

    func checkAuthorization() throws {
        try Task.checkCancellation()
        guard isAuthorized() else { throw ControlError(.accessDisabled, "Access was revoked.") }
    }
}
