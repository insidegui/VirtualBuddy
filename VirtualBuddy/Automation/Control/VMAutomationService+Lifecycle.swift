import VirtualCore
import VirtualUI

extension VMAutomationService {
    func invalidState(_ vm: VBVirtualMachine, _ controller: VMController, _ consequence: String) -> ControlError {
        ControlError(.invalidState, "\(vm.name.wrappedInSmartQuotes) is \(controller.state.controlDescription), \(consequence).")
    }

    func requireInstalled(_ vm: VBVirtualMachine) throws {
        guard !vm.needsInstall else {
            throw VMLifecycleFailure(reason: .notInstalled, underlying: ControlError(.invalidState,
                "\(vm.name.wrappedInSmartQuotes) hasn't finished installing. Open it in VirtualBuddy to continue the installation."))
        }
    }

    func sessionController(for vm: VBVirtualMachine) throws -> VMController {
        guard let controller = controller(for: vm) else {
            throw VMLifecycleFailure(reason: .noSession, underlying: ControlError(.invalidState, "\(vm.name.wrappedInSmartQuotes) isn't running."))
        }
        return controller
    }

    fileprivate func start(_ vm: VBVirtualMachine, options sessionOptions: VMSessionOptions, discardSavedState: Bool,
                           isolateClipboard: Bool, minimized: Bool) async throws -> VMController {
        guard !isolateClipboard || vm.configuration.systemType == .mac else {
            throw ControlError(.unsupported, "--no-clipboard requires a macOS guest. For Linux, turn off Share Clipboard in Sharing settings.")
        }
        let controller = try session(for: vm, initiallyMinimized: minimized).controller

        if controller.state.isRunning || controller.state.isPaused {
            // A guest may already have received the host's clipboard. Don't
            // resume it or report a successful isolated start in that case.
            guard !isolateClipboard || !controller.clipboardSharingEnabled else {
                throw invalidState(vm, controller, "with clipboard sharing enabled. Shut it down before using --no-clipboard")
            }
            guard !sessionOptions.requestsSpecialBoot else {
                throw invalidState(vm, controller, "and it has to be stopped before it can start with different boot options")
            }
            if controller.canResume { try await controller.resume() }
        } else {
            guard controller.canStart else { throw invalidState(vm, controller, "so it can't be started right now") }

            controller.reloadSavedSession()
            controller.options = sessionOptions

            do {
                try await controller.start(discardingSavedSession: discardSavedState && controller.savedSession != nil,
                                           unattended: true, isolateClipboard: isolateClipboard)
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

        // Another start may have acquired the controller's lifecycle lease first.
        guard !isolateClipboard || !controller.clipboardSharingEnabled else {
            throw ControlError(.invalidState, "The virtual machine started with clipboard sharing enabled.")
        }
        return controller
    }

    /// Always wait for the same run that received the shutdown request.
    @MainActor
    struct ShutdownTarget {
        let controller: VMController
        let run: VMRun

        func didShutDown() throws -> Bool {
            guard controller.currentRun === run else {
                throw ControlError(.invalidState, "The virtual machine was saved or replaced during shutdown.")
            }
            switch run.phase {
            case .guestStopped: return true
            case .failed(let error): throw ControlError(.failure, error.localizedDescription)
            case .forced, .saved: throw ControlError(.invalidState, "The host stopped the virtual machine during shutdown.")
            case .cleaningUp: return false
            case .active:
                guard controller.state.isRunning else {
                    throw ControlError(.invalidState, "The virtual machine changed state during shutdown.")
                }
                return false
            }
        }
    }

    func shutdownTarget(for vm: VBVirtualMachine) throws -> ShutdownTarget {
        let controller = try sessionController(for: vm)
        guard controller.state.isActive else { throw invalidState(vm, controller, "so there's nothing to stop") }
        guard let run = controller.currentRun, controller.state.isRunning || controller.state.isPaused else {
            throw invalidState(vm, controller, "so it can't be asked to shut down")
        }
        return ShutdownTarget(controller: controller, run: run)
    }

    fileprivate func shutdown(_ context: VMOperationContext) async throws -> ShutdownTarget {
        let target = try shutdownTarget(for: context.vm)
        let controller = target.controller
        // A paused guest can't act on the request.
        if controller.state.isPaused { try await controller.resume() }
        try context.checkAuthorization()
        try await controller.stop {
            try context.checkAuthorization()
            guard controller.currentRun === target.run, controller.state.isRunning, case .active = target.run.phase else {
                throw ControlError(.invalidState, "The virtual machine changed before the shutdown request.")
            }
        }
        return target
    }
}

/// Only the reason is suitable for disclosure to MCP. The CLI also reports
/// the underlying error, which may contain paths or other private information.
struct VMLifecycleFailure: Error {
    enum Reason { case notInstalled, noSession, unavailable, failed }
    let reason: Reason
    let underlying: Error
}

extension VMInteractionService {
    enum StartupResult {
        case running(VMController)
        case screen(ScreenResult)
    }

    /// Ordinary CLI lifecycle requests are management commands. Only MCP records
    /// them as automation. CLI screen waits and dialog confirmation log separately.
    private func lifecycle<Result>(_ operation: AutomationActivity.Operation, in context: VMOperationContext,
                                   perform: () async throws -> Result) async throws -> Result {
        try context.checkAuthorization()
        if context.interface == .mcp {
            record(operation, from: context.source, for: context.vm)
        }
        do {
            return try await perform()
        } catch let failure as VMLifecycleFailure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw VMLifecycleFailure(reason: .failed, underlying: error)
        }
    }

    func start(_ context: VMOperationContext, options: VMSessionOptions = .default, discardSavedState: Bool = false,
               isolateClipboard: Bool = false, minimized: Bool = false,
               waitFor: AutomationRequest.StartupWait, timeout: Double?, includePNG: Bool) async throws -> StartupResult {
        let vm = context.vm
        let seconds = try waitFor == .running ? nil : ScreenWaitTimeout.validate(timeout)
        if minimized, seconds != nil, !DisplayGeometry.supportsMinimizedCapture {
            throw ControlError(.unsupported, "Waiting for a minimized display requires macOS 27 or later.")
        }
        let controller = try await lifecycle(.start, in: context) {
            try automation.requireInstalled(vm)
            if seconds != nil { try requireScreenAccess(vm) }
            if minimized, automation.sessionManager.session(for: vm) != nil {
                _ = try await setWindowMinimized(true, in: context)
                try context.checkAuthorization()
            }
            let controller = try await automation.start(vm, options: options, discardSavedState: discardSavedState,
                                                        isolateClipboard: isolateClipboard, minimized: minimized)
            if minimized, automation.sessionManager.session(for: vm)?.windowDimensions(resizingTo: nil)?.minimized != true {
                throw ControlError(.invalidState, "The virtual machine is running, but its window isn’t minimized.")
            }
            return controller
        }
        guard let seconds else { return .running(controller) }
        try context.checkAuthorization()
        try requireScreenAccess(vm)
        if context.interface == .commandLine {
            record(.waitForScreen, from: context.source, for: vm)
        }
        let condition: AutomationRequest.ScreenCondition? = waitFor == .interactive ? .interactive : nil
        return .screen(try await captureScreen(context, condition: condition, timeout: seconds, includePNG: includePNG))
    }

    func pause(_ context: VMOperationContext) async throws {
        try await lifecycle(.pause, in: context) {
            let controller = try automation.sessionController(for: context.vm)
            guard controller.canPause else {
                throw VMLifecycleFailure(reason: .unavailable, underlying: automation.invalidState(context.vm, controller, "so it can't be paused"))
            }
            try await controller.pause()
        }
    }

    func resume(_ context: VMOperationContext) async throws {
        try await lifecycle(.resume, in: context) {
            let controller = try automation.sessionController(for: context.vm)
            guard controller.canResume else {
                throw VMLifecycleFailure(reason: .unavailable, underlying: automation.invalidState(context.vm, controller,
                    "so there's nothing to resume. Use `vbctl start` to start it"))
            }
            try await controller.resume()
        }
    }

    @discardableResult
    func shutdown(_ context: VMOperationContext) async throws -> VMAutomationService.ShutdownTarget {
        try await lifecycle(.shutdown, in: context) {
            try await automation.shutdown(context)
        }
    }
}
