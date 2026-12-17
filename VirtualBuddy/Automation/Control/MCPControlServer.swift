import Foundation
import MacDebugHost
import MacDebugProtocol
import VirtualWormhole
import OSLog
import VirtualCore
import VirtualUI

extension AutomationRequest.Action {
    var permission: VMAccess {
        switch self {
        case .list, .status, .screenshot, .waitForScreen, .capture: .view
        case .debug, .waitForDebugRun, .start, .shutdown, .pause, .resume, .input: .control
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
    private let agents: MCPAgentAuthorizer
    private var policyRevision: UInt = 0

    private struct AuthorizedRequest {
        let action: AutomationRequest.Action
        let vm: UUID?
        let access: MCPAgentAuthorizer.Access
    }

    private let activity: DebugRunActivity

    init(interaction: VMInteractionService, activity: DebugRunActivity? = nil, enabled: @escaping () -> Bool = { MCPAccess.isEnabled }) {
        self.interaction = interaction
        self.activity = activity ?? DebugRunActivity()
        self.enabled = enabled
        agents = MCPAgentAuthorizer(session: interaction.security)
        agents.onExit = { [weak self] in self?.listener?.reauthorize() }
    }

    func refresh() throws {
        guard enabled() else { return stop() }
        if let listener {
            policyRevision &+= 1
            agents.policyChanged()
            listener.reauthorize()
            return
        }
        let endpoint = try AutomationEndpoint(role: .host)
        let listener = LocalControlListener(url: endpoint.url, runtime: AutomationEndpoint.runtime, peer: { endpoint.peer }) { [weak self] socket, id, peer in
            await self?.serve(socket, id: id, peer: peer)
        }
        try listener.start()
        self.listener = listener
    }

    func stop() {
        interaction.clearScreenHistory(for: .mcp)
        agents.reset()
        listener?.stop()
        listener = nil
    }

    private func serve(_ socket: DebugSocket, id: UUID, peer: audit_token_t) async {
        guard let request = try? await socket.receive(AutomationRequest.self, within: .seconds(10)) else { return }
        let connection = MCPAgentConnection(peer: peer, parent: request.parentAuditToken)
        await LocalControlListener.whileConnected(to: socket) { [self] in
            do {
                let (reply, data) = try await handle(request, from: connection, id: id)
                try Task.checkCancellation()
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
    private func target(_ request: AuthorizedRequest) -> VBVirtualMachine? {
        guard let id = request.vm, let vm = automation.library.virtualMachines.first(where: { $0.uuid == id }),
              interaction.access(vm).allows(request.action.permission) else { return nil }
        return vm
    }

    private func isAuthorized(_ request: AuthorizedRequest) -> Bool {
        guard enabled(), agents.permits(request.access) else { return false }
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
        let guest = running ? session?.controller.debugGuestSession : nil
        let live = connected ? guest?.currentSystemInformation : nil
        let report = live ?? (session?.controller.virtualMachineModel ?? vm).guestSystemInformation?.information
        let system = AutomationMachine.System(family: vm.configuration.systemType == .mac ? "macOS" : "Linux",
                                              version: report?.osVersion, build: report?.osBuild,
                                              source: report == nil ? nil : live == nil ? "cached" : "live")
        return AutomationMachine(uuid: vm.uuid, name: vm.name, state: state, access: access.rawValue,
                                 displayReady: displayReady, guestAppConnected: connected, readiness: readiness, readinessSource: source,
                                 system: system, supportsDebugging: guest?.supportsDebugging)
    }

    func handle(_ request: AutomationRequest, from connection: MCPAgentConnection? = nil, id: UUID? = nil) async throws -> (AutomationReply, Data?) {
        try Task.checkCancellation()
        guard enabled() else { throw AutomationFailure("MCP access is off.") }
        guard request.version == AutomationRequest.version else {
            throw AutomationFailure("Restart VirtualBuddy and the MCP client to use matching versions.")
        }
        let access = try await agents.authorize(connection)
        try Task.checkCancellation()
        guard enabled(), agents.permits(access) else { throw AutomationFailure("Access was revoked.") }
        let authorized = AuthorizedRequest(action: request.action, vm: request.vm, access: access)
        if let id {
            listener?.monitor(id) { [weak self, policyRevision] in
                // A list may include several grants. Discard it on policy changes, but not when another agent exits.
                if case .list = authorized.action, self?.policyRevision != policyRevision { return false }
                return self?.isAuthorized(authorized) == true
            }
        }
        let result = try await perform(authorized)
        try Task.checkCancellation()
        guard isAuthorized(authorized) else { throw AutomationFailure("Access was revoked.") }
        return result
    }

    private func perform(_ request: AuthorizedRequest) async throws -> (AutomationReply, Data?) {
        let source = AutomationActivity.Source.mcp(clientName: request.access.clientName)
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
        case .debug(let project, let create):
            interaction.record(create ? .setupDebugging : .debugStatus, from: source, for: vm)
            return (.debug(try await preflight(project, create: create, vm: vm, request: request)), nil)
        case .waitForDebugRun(let binding, let run, let timeout):
            interaction.record(.waitForDebugRun, from: source, for: vm)
            return (.run(try await waitForRun(binding: binding, run: run, timeout: timeout, request: request)), nil)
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

    private func preflight(_ project: DebugProject, create: Bool, vm: VBVirtualMachine,
                           request: AuthorizedRequest) async throws -> DebugStatus {
        guard project.valid else { throw AutomationFailure("Check the project path and scheme.") }
        let workspace = URL(fileURLWithPath: project.workspace, isDirectory: true).standardizedFileURL
        let controller = automation.controller(for: vm)
        let guest = controller?.state.isRunning == true ? controller?.debugGuestSession : nil
        var result = DebugStatus(configuration: "permissionRequired",
                                 developerFeatures: (try? VBSettings.current.requireDeveloperFeatures()) != nil,
                                 customLLDBCommands: CustomLLDBCommands.isEnabled,
                                 guestConnected: guest?.isConnected == true, supportsDebugging: guest?.supportsDebugging == true)
        guard result.developerFeatures else {
            result.blockers = ["Developer features are off or restricted. Review VirtualBuddy Settings → Developer."]
            return result
        }
        guard interaction.security.allowsDebugSetup else {
            result.blockers = ["Turn on Allow agents to set up Xcode debugging in VirtualBuddy Settings → Developer."]
            return result
        }
        guard let scope = interaction.security.debugProjectScope(for: workspace) else {
            result.blockers = [interaction.security.allowsAllProjectFolders
                ? "Use a local Xcode project or workspace without symbolic links."
                : "Approve the project’s parent folder in VirtualBuddy Settings → Developer."]
            return result
        }
        guard vm.configuration.systemType == .mac, !vm.needsInstall, vm.configuration.guestAdditionsEnabled,
              vm.guestAppSupport == .full else {
            result.configuration = "unsupported"
            result.blockers = ["Choose an installed macOS virtual machine with guest additions enabled."]
            return result
        }
        if !result.customLLDBCommands {
            result.blockers.append("Turn on Custom LLDB Commands in Developer settings and relaunch Xcode.")
        }
        if !result.guestConnected {
            result.blockers.append("Start or resume the virtual machine, log in and open VirtualBuddyGuest.")
        } else if !result.supportsDebugging {
            result.blockers.append("Update VirtualBuddyGuest from the guest disk.")
        } else {
            do {
                result.debugServerAvailable = try await guest?.debugServerAvailable()
                if result.debugServerAvailable == false {
                    result.blockers.append("Install Apple’s Command Line Tools or Xcode in the guest.")
                }
            } catch {
                result.blockers.append("Check the guest connection and retry the debugger check.")
            }
        }
        let setup: DebugScheme.Setup
        do {
            let inspection = try await DebugScheme.inspect(in: workspace, scheme: project.scheme, destination: vm.uuid,
                                                          named: vm.name, scope: scope, configuration: VirtualBuddyDebugging.host,
                                                          bindings: VirtualBuddyDebugging.bindings)
            try Task.checkCancellation()
            guard isAuthorized(request), interaction.security.debugProjectScope(for: workspace) == scope,
                  (try? VBSettings.current.requireDeveloperFeatures()) != nil else { throw AutomationFailure("Access changed.") }
            setup = create && result.customLLDBCommands ? try inspection.ensure() : inspection.status
        } catch let failure as AutomationFailure {
            throw failure
        } catch {
            throw AutomationFailure("Check the project, its referenced projects and personal schemes. Check folder permissions and avoid symbolic links.")
        }
        result.configuration = setup.state.rawValue
        result.created = setup.created
        result.scheme = setup.file?.deletingPathExtension().lastPathComponent
        result.bindingID = setup.binding
        result.nextRunID = setup.binding.map { activity.nextRun(for: $0) }
        switch setup.state {
        case .configured: break
        case .notConfigured, .needsRepair: result.blockers.append("Call ensure_xcode_debug_scheme with the original scheme.")
        case .unsupported: result.blockers.append("Choose a macOS application scheme.")
        case .ambiguous: result.blockers.append("Open the containing project or disambiguate the app schemes in Xcode.")
        }
        result.ready = result.blockers.isEmpty
        return result
    }

    private func waitForRun(binding: UUID, run: UUID, timeout: Int, request: AuthorizedRequest) async throws -> DebugRunStatus {
        guard AutomationRequest.timeoutRange.contains(timeout),
              let approval = try VirtualBuddyDebugging.bindings.binding(for: binding),
              approval.destination == request.vm else { throw AutomationFailure("Repeat xcode_debug_status before Run.") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while true {
            try Task.checkCancellation()
            guard isAuthorized(request), interaction.security.debugProjectScope(for: approval.scheme) != nil,
                  (try? VBSettings.current.requireDeveloperFeatures()) != nil,
                  let state = activity.run(run, for: binding) else {
                throw AutomationFailure("Access changed or the run expired. Repeat xcode_debug_status before Run.")
            }
            if !state.phase.isWaiting || ContinuousClock.now >= deadline {
                return DebugRunStatus(runID: run, phase: state.phase.rawValue, failedDuring: state.failedDuring?.rawValue,
                                      timedOut: state.phase.isWaiting)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private func screen(_ vm: VBVirtualMachine, request: AuthorizedRequest, condition: AutomationRequest.ScreenCondition?,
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
                             request: AuthorizedRequest) throws -> (AutomationReply, Data?) {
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
