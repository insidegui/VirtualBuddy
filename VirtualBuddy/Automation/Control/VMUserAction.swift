import VirtualCore

/// A built-in operation selected by a user in a VM window. Each implementation
/// owns its steps and checks the managed preferences that apply to that action.
/// Never construct an action from a command, URL, or other external request.
@MainActor
protocol VMUserAction {
    var languages: [String] { get }
    func validate(for vm: VBVirtualMachine) throws
    func perform(in dialog: DialogSession, until deadline: ContinuousClock.Instant) async throws
}

/// Bound synchronously at the point of invocation. This cannot be used as a
/// VMOperationContext, even while the action is running.
@MainActor
final class VMUserActionAuthorization {
    private enum State {
        case ready
        case running(Task<Void, Error>)
        case finished
    }
    private var state = State.ready
    private let action: any VMUserAction
    private let vm: VBVirtualMachine
    private let identity: AutomationIdentity
    private let run: VMRun
    private let deadline: ContinuousClock.Instant
    private let checkPause: @MainActor () throws -> Void

    init(action: any VMUserAction, vm: VBVirtualMachine, identity: AutomationIdentity, run: VMRun,
         security: SecuritySettingsSession, timeout: Double = Double(AutomationRequest.defaultTimeout)) throws {
        self.action = action
        self.vm = vm
        self.identity = identity
        self.run = run
        self.deadline = .now + .seconds(try ScreenWaitTimeout.validate(timeout))
        self.checkPause = security.automationPauseCheck(for: identity)
    }

    func check(in library: VMLibraryController, currentRun: VMRun?) throws {
        try Task.checkCancellation()
        switch state {
        case .ready: break
        case .running(let task):
            if task.isCancelled { throw CancellationError() }
        case .finished: throw CancellationError()
        }
        guard currentRun === run, case .active = run.phase,
              !library.hasIdentifierConflict(vm),
              let current = library.virtualMachines.first(where: { $0.uuid == vm.uuid }),
              try AutomationIdentity(current) == identity, try AutomationIdentity(vm) == identity else {
            throw ControlError(.invalidState, "The virtual machine changed. Start the action again.")
        }
        // A local action never inherits ownership from an enclosing command.
        guard !library.reservations.isReserved(current) else { throw VMReservationError.busy }
        try checkPause()
        try action.validate(for: current)
        guard ContinuousClock.now < deadline else {
            throw ControlError(.timedOut, "Timed out waiting for the guest.")
        }
    }

    func interrupt() {
        if case .running(let task) = state { task.cancel() }
    }

    func start(reservations: VMReservationCoordinator,
               observe: () throws -> (dialog: DialogSession, end: () -> Void)) throws -> Task<Void, Error> {
        guard case .ready = state else {
            throw ControlError(.invalidState, "This action has already started.")
        }
        let (dialog, end) = try observe()
        let task = Task {
            let timer = Task {
                try await Task.sleep(until: deadline, clock: .continuous)
                interrupt()
            }
            defer {
                timer.cancel()
                state = .finished
                end()
            }
            do {
                try await reservations.withOperation(on: vm) { [self] in
                    try dialog.check(until: deadline)
                    try await action.perform(in: dialog, until: deadline)
                    try dialog.check(until: deadline)
                }
            } catch is CancellationError where ContinuousClock.now >= deadline {
                throw ControlError(.timedOut, "Timed out waiting for the guest.")
            }
        }
        state = .running(task)
        return task
    }
}
