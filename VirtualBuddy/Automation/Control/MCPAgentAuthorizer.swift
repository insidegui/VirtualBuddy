import Foundation
import VirtualCore
import VirtualUI

/// One stdio session spans many short-lived authenticated sockets.
@MainActor
final class MCPAgentAuthorizer {
    struct Access {
        let connection: MCPAgentConnection?
        let agent: MCPAgent?
        let unrestricted: Bool

        var clientName: String? {
            guard let agent, let signature = agent.signature else { return nil }
            return "\(agent.name) (\(signature.team))"
        }
    }

    private final class Client {
        let agent: MCPAgent
        let watchers: [DispatchSourceProcess]

        init(_ agent: MCPAgent, connection: MCPAgentConnection, onExit: @escaping @MainActor () -> Void) {
            self.agent = agent
            watchers = [connection.helperPID, connection.parentPID].map { pid in
                let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: [.exit, .exec], queue: .main)
                source.setEventHandler { MainActor.assumeIsolated { onExit() } }
                source.resume()
                return source
            }
        }

        deinit { watchers.forEach { $0.cancel() } }
    }

    private final class Review {
        let agent: MCPAgent
        var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        var task: Task<Void, Never>?
        var timeout: Task<Void, Never>?

        init(agent: MCPAgent) { self.agent = agent }

        func finish(_ allowed: Bool) {
            task?.cancel()
            timeout?.cancel()
            for waiter in waiters.values { waiter.resume(returning: allowed) }
            waiters.removeAll()
        }
    }

    private let session: SecuritySettingsSession
    private let prompt: @MainActor (MCPAgent) async -> MCPAgentApproval.Decision
    private var clients: [MCPAgentConnection: Client] = [:]
    private var review: Review?
    private var deniedUntil: [String: ContinuousClock.Instant] = [:]
    var onExit: (() -> Void)?

    init(session: SecuritySettingsSession,
         prompt: @escaping @MainActor (MCPAgent) async -> MCPAgentApproval.Decision = { await MCPAgentApproval.request(for: $0) }) {
        self.session = session
        self.prompt = prompt
    }

    func reset() {
        review?.finish(false)
        review = nil
        for client in clients.values { session.endMCPAgentSession(client.agent.id) }
        clients.removeAll()
        deniedUntil.removeAll()
    }

    func policyChanged() {
        // Discard pending approvals if access changed while the user was reviewing them.
        review?.finish(false)
        review = nil
    }

    private func remove(_ key: MCPAgentConnection) {
        guard let client = clients.removeValue(forKey: key) else { return }
        if review?.agent.id == client.agent.id { policyChanged() }
        session.endMCPAgentSession(client.agent.id)
        onExit?()
    }

    private func resolve(_ key: MCPAgentConnection) async -> MCPAgent? {
        if let client = clients[key] { return client.agent }
        guard let agent = await key.identify(), !Task.isCancelled, key.isCurrent else { return nil }
        // Another request from this helper may have finished validation first.
        if let client = clients[key] { return client.agent }
        clients[key] = Client(agent, connection: key) { [weak self] in self?.remove(key) }
        guard key.isCurrent else { remove(key); return nil }
        return agent
    }

    func permits(_ access: Access) -> Bool {
        guard let policy = try? session.mcpAgentPolicy() else { return false }
        if access.unrestricted { return policy.allowsAnyAgent }
        guard let key = access.connection, let agent = access.agent,
              clients[key]?.agent.id == agent.id, key.isCurrent else { return false }
        return policy.remembers(agent) || session.temporaryMCPAgents.contains(agent)
    }

    func authorize(_ key: MCPAgentConnection?) async throws -> Access {
        var agent: MCPAgent?
        if let key { agent = await resolve(key) }
        try Task.checkCancellation()
        guard let policy = try? session.mcpAgentPolicy() else {
            throw AutomationFailure("VirtualBuddy couldn’t read agent permissions.")
        }
        let access = Access(connection: key, agent: agent, unrestricted: policy.allowsAnyAgent)
        if permits(access) { return access }
        guard let key, let agent, key.isCurrent else {
            throw AutomationFailure("VirtualBuddy couldn’t identify the agent. Launch vbctl mcp directly from the client.")
        }
        let identity = agent.signature.map { $0.team + ":" + $0.identifier } ?? agent.executable.path
        deniedUntil = deniedUntil.filter { $0.value > .now }
        guard deniedUntil[identity] == nil else { throw AutomationFailure("Agent access was denied. Try again later.") }
        if let review, review.agent.id != agent.id {
            throw AutomationFailure("Another agent is waiting for approval in VirtualBuddy. Try again shortly.")
        }
        guard await ask(agent, key: key, identity: identity), permits(access) else {
            throw AutomationFailure("Agent access wasn’t approved in VirtualBuddy.")
        }
        return access
    }

    private func ask(_ agent: MCPAgent, key: MCPAgentConnection, identity: String) async -> Bool {
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let review {
                    review.waiters[waiter] = continuation
                    return
                }
                let request = Review(agent: agent)
                request.waiters[waiter] = continuation
                review = request
                request.timeout = Task { [weak self, weak request] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    guard let self, let request, self.review === request else { return }
                    self.policyChanged()
                }
                request.task = Task { [weak self, weak request] in
                    guard let self, let request, !Task.isCancelled else { return }
                    let decision = await self.prompt(agent)
                    guard self.review === request else { return }
                    var approved = false
                    if decision == .deny {
                        self.deniedUntil[identity] = .now.advanced(by: .seconds(30))
                    } else {
                        do {
                            try await self.session.approveMCPAgent(agent, remember: decision == .always) {
                                self.review === request && key.isCurrent
                            }
                            approved = true
                        } catch {
                            approved = false
                        }
                    }
                    guard self.review === request else { return }
                    self.review = nil
                    request.finish(approved)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let request = self.review,
                      let continuation = request.waiters.removeValue(forKey: waiter) else { return }
                continuation.resume(returning: false)
                if request.waiters.isEmpty { self.policyChanged() }
            }
        }
    }
}
