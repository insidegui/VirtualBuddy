import Foundation
import MacDebugProtocol
import OSLog
import VirtualCore
import VirtualUI

extension AutomationRequest.Action {
    var permission: VMAccess {
        switch self {
        case .list, .status, .screenshot, .waitForScreen, .capture: .view
        case .start, .shutdown, .pause, .resume, .input: .control
        }
    }
}

@MainActor
final class MCPControlServer {
    private let interaction: VMInteractionService
    private var automation: VMAutomationService { interaction.automation }
    private let logger = Logger(for: MCPControlServer.self)
    private var listener: LocalControlListener?
    private let enabled: () -> Bool

    init(interaction: VMInteractionService, enabled: @escaping () -> Bool = { MCPAccess.isEnabled }) {
        self.interaction = interaction
        self.enabled = enabled
    }

    func refresh() throws {
        guard enabled() else { return stop() }
        if let listener {
            listener.reauthorize()
            return
        }
        let endpoint = try AutomationEndpoint(role: .host)
        let listener = LocalControlListener(url: endpoint.url, runtime: AutomationEndpoint.runtime, peer: { endpoint.peer }) { [weak self] socket, id in
            await self?.serve(socket, id: id)
        }
        try listener.start()
        self.listener = listener
    }

    func stop() {
        interaction.clearScreenHistory(for: .mcp)
        listener?.stop()
        listener = nil
    }

    private func serve(_ socket: DebugSocket, id: UUID) async {
        guard let request = try? await socket.receive(AutomationRequest.self, within: .seconds(10)) else { return }
        listener?.monitor(id) { [weak self] in
            // A list may include several grants. Discard any in-flight listing on a policy change.
            if case .list = request.action { return false }
            return self?.isAuthorized(request) == true
        }
        await LocalControlListener.whileConnected(to: socket) { [self] in
            do {
                let (reply, data) = try await handle(request)
                try Task.checkCancellation()
                guard isAuthorized(request) else { throw AutomationFailure("Access was revoked.") }
                try await socket.send(reply)
                if let data { try await socket.write(data) }
            } catch {
                guard !Task.isCancelled else { return }
                logger.notice("MCP request failed or was denied")
                // Host and framework errors may contain paths, names or other private data.
                let message = (error as? AutomationFailure)?.message ?? "The request failed. Check the virtual machine’s status in VirtualBuddy."
                try? await socket.send(AutomationReply.failure(message))
            }
        }
    }

    /// Resolve only an exact, unique UUID. Never pass an agent's selection
    /// through the CLI's name-first resolver or disclose why a VM was omitted.
    private func target(_ request: AutomationRequest) -> VBVirtualMachine? {
        guard let id = request.vm, let vm = automation.library.virtualMachines.first(where: { $0.uuid == id }),
              interaction.access(vm).allows(request.action.permission) else { return nil }
        return vm
    }

    private func isAuthorized(_ request: AutomationRequest) -> Bool {
        guard enabled() else { return false }
        if case .list = request.action { return true }
        return target(request) != nil
    }

    private func status(_ vm: VBVirtualMachine) -> AutomationMachine? {
        let access = interaction.access(vm)
        guard access != .off else { return nil }
        let session = automation.sessionManager.session(for: vm)
        let state = automation.controller(for: vm)?.state.controlName
            ?? (vm.needsInstall ? "not-installed" : vm.savedSession == nil ? "stopped" : "saved")
        let running = session?.controller.state.isRunning == true
        let connected = running && session?.controller.isGuestAppConnected == true
        let displayReady = session.flatMap { DisplayGeometry($0) } != nil
        let source = displayReady ? session.flatMap { interaction.readinessSource(vm, session: $0, interface: .mcp) } : nil
        let readiness: AutomationMachine.Readiness
        if source != nil { readiness = .interactive }
        else if displayReady { readiness = .display }
        else if running { readiness = .running }
        else { readiness = .unavailable }
        return AutomationMachine(uuid: vm.uuid, name: vm.name, state: state, access: access.rawValue,
                                 displayReady: displayReady, guestAppConnected: connected, readiness: readiness, readinessSource: source)
    }

    func handle(_ request: AutomationRequest) async throws -> (AutomationReply, Data?) {
        try Task.checkCancellation()
        guard enabled() else { throw AutomationFailure("MCP access is off.") }
        guard request.version == AutomationRequest.version else {
            throw AutomationFailure("Restart VirtualBuddy and the MCP client to use matching versions.")
        }
        let source = AutomationActivity.Source.mcp(clientName: request.clientName)
        if case .list = request.action {
            let machines = automation.library.virtualMachines
                .filter { request.vm == nil || $0.uuid == request.vm }
                .compactMap { vm -> AutomationMachine? in
                    guard let machine = status(vm) else { return nil }
                    interaction.record(.list, from: source, for: vm)
                    return machine
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return (.machines(machines), nil)
        }
        guard let vm = target(request) else {
            throw AutomationFailure("The virtual machine is unavailable. Check list_vms, look for paused automation in the toolbar, and review access in Security settings.")
        }

        switch request.action {
        case .list: break
        case .status: interaction.record(.status, from: source, for: vm)
        case .capture(let capture):
            do {
                let result = try await interaction.capture(capture, of: vm, from: source)
                return try screenReply(result, vm: vm, request: request)
            } catch let error as ControlError {
                throw AutomationFailure(error.message)
            }
        case .input(let action, let geometry, let observe):
            do {
                if let result = try await interaction.input(action, to: vm, timeout: 60, source: source, token: geometry, observe: observe) {
                    return try screenReply(result, vm: vm, request: request)
                }
            } catch let error as ControlError {
                throw AutomationFailure(error.message)
            }
        case .screenshot:
            interaction.record(.screenshot, from: source, for: vm)
            return try await screen(vm, request: request, condition: nil, timeout: 0)
        case .waitForScreen(let condition, let timeout):
            guard AutomationRequest.timeoutRange.contains(timeout) else { throw AutomationFailure("Invalid timeout.") }
            interaction.record(.waitForScreen, from: source, for: vm)
            return try await screen(vm, request: request, condition: condition, timeout: timeout)
        case .start(let mode, let timeout):
            guard AutomationRequest.timeoutRange.contains(timeout) else { throw AutomationFailure("Invalid timeout.") }
            try await changeState(request.action, of: vm, from: source)
            if mode != .running {
                return try await screen(vm, request: request, condition: mode == .interactive ? .interactive : nil, timeout: timeout)
            }
        case .shutdown, .pause, .resume:
            try await changeState(request.action, of: vm, from: source)
        }
        guard let result = status(vm) else { throw AutomationFailure("Access was revoked.") }
        return (.status(result), nil)
    }

    private func screen(_ vm: VBVirtualMachine, request: AutomationRequest, condition: AutomationRequest.ScreenCondition?,
                        timeout: Int) async throws -> (AutomationReply, Data?) {
        do {
            let result = try await interaction.screen(vm, condition: condition, timeout: Double(timeout), interface: .mcp, includePNG: true) {
                self.isAuthorized(request)
            }
            return try screenReply(result, vm: vm, request: request)
        } catch let error as ControlError {
            throw AutomationFailure(error.message)
        }
    }

    private func screenReply(_ result: VMInteractionService.ScreenResult, vm: VBVirtualMachine,
                             request: AutomationRequest) throws -> (AutomationReply, Data?) {
        guard isAuthorized(request), let machine = status(vm) else { throw AutomationFailure("Access was revoked.") }
        var media = result.media
        var data = result.data
        if let bytes = try media?.detachBytes() {
            if data == nil { data = bytes } else { data?.append(bytes) }
        }
        return (.screen(machine, result.image, timedOut: result.timedOut, media: media), data)
    }

    private func changeState(_ action: AutomationRequest.Action, of vm: VBVirtualMachine, from source: AutomationActivity.Source) async throws {
        let operation: AutomationActivity.Operation
        switch action {
        case .start: operation = .start
        case .shutdown: operation = .shutdown
        case .pause: operation = .pause
        case .resume: operation = .resume
        default: throw AutomationFailure("Invalid virtual machine operation.")
        }
        interaction.record(operation, from: source, for: vm)
        logger.debug("Requested VM lifecycle change via MCP")
        do {
            if case .start = action {
                guard !vm.needsInstall else { throw AutomationFailure("Finish installation in VirtualBuddy first.") }
                _ = try await automation.start(vm, options: ControlStartOptions())
                return
            }
            guard let controller = automation.controller(for: vm) else { throw AutomationFailure("The virtual machine isn’t running.") }
            switch action {
            case .shutdown: try await automation.shutdown(vm, controller: controller)
            case .pause where controller.canPause: try await controller.pause()
            case .resume where controller.canResume: try await controller.resume()
            default: throw AutomationFailure("This action isn’t available in the current state. Check vm_status.")
            }
        } catch let error as AutomationFailure {
            throw error
        } catch {
            try Task.checkCancellation()
            throw AutomationFailure("Check vm_status and resolve any startup or saved session issues in VirtualBuddy.")
        }
    }
}
