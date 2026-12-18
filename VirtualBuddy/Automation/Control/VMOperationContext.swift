import VirtualCore

enum AutomationInterface {
    case commandLine, mcp
}

/// Bound by the host after resolving the target and authenticating the caller.
/// The listener also cancels the task on disconnect or a change of policy.
@MainActor
struct VMOperationContext {
    let vm: VBVirtualMachine
    let source: AutomationActivity.Source
    let isAuthorized: @MainActor () -> Bool

    var interface: AutomationInterface {
        switch source {
        case .commandLine: .commandLine
        case .mcp: .mcp
        }
    }

    func checkAuthorization() throws {
        try Task.checkCancellation()
        guard isAuthorized() else { throw ControlError(.accessDisabled, "Access was revoked.") }
    }
}
