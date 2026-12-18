import VirtualCore
import VirtualUI

extension VMAutomationService {
    func invalidState(_ vm: VBVirtualMachine, _ controller: VMController, _ consequence: String) -> ControlError {
        ControlError(.invalidState, "\(vm.name.wrappedInSmartQuotes) is \(controller.state.controlDescription), \(consequence).")
    }

    func start(_ vm: VBVirtualMachine, options: ControlStartOptions) async throws -> VMController {
        let sessionOptions = VMSessionOptions(
            bootInRecoveryMode: options.recovery,
            bootInDFUMode: options.dfu,
            bootOnInstallDevice: options.installDevice
        )

        let controller = try session(for: vm).controller

        if controller.state.isRunning || controller.state.isPaused {
            guard !sessionOptions.requestsSpecialBoot else {
                throw invalidState(vm, controller, "and it has to be stopped before it can start with different boot options")
            }
            if controller.canResume { try await controller.resume() }
        } else {
            guard controller.canStart else { throw invalidState(vm, controller, "so it can't be started right now") }

            controller.reloadSavedSession()
            controller.options = sessionOptions

            do {
                try await controller.start(discardingSavedSession: options.discardSavedState && controller.savedSession != nil, unattended: true)
            } catch SavedSessionError.discardConfirmationRequired {
                throw ControlError(.invalidState, "\(vm.name.wrappedInSmartQuotes) has a saved state, which these boot options can't continue from. Pass --discard-saved-state to delete the saved state and start anyway.")
            } catch SavedSessionError.recoveryRequired(let issue) {
                throw ControlError(.invalidState, "\(issue.explanation) Open \(vm.name.wrappedInSmartQuotes) in VirtualBuddy to decide what to do with its saved state.")
            } catch SavedSessionError.restoreFailed(let error) {
                throw ControlError(.failure, "The saved state of \(vm.name.wrappedInSmartQuotes) couldn't be restored. \(error.localizedDescription) Pass --discard-saved-state to delete the saved state and start anyway.")
            }

            guard controller.state.isRunning else {
                throw ControlError(.failure, "\(vm.name.wrappedInSmartQuotes) didn't start. It's \(controller.state.controlDescription).")
            }
        }

        return controller
    }

    func shutdown(_ vm: VBVirtualMachine, controller: VMController) async throws {
        guard let run = controller.currentRun, controller.state.isRunning || controller.state.isPaused else {
            throw invalidState(vm, controller, "so it can't be asked to shut down. Pass --force to stop it regardless")
        }

        // A paused guest can't act on the request.
        if controller.state.isPaused { try await controller.resume() }
        try Task.checkCancellation()
        try await controller.stop {
            try Task.checkCancellation()
            guard controller.currentRun === run, controller.state.isRunning, case .active = run.phase else {
                throw ControlError(.invalidState, "The virtual machine changed before the shutdown request.")
            }
        }
    }
}
