import Foundation
import Testing
@testable import VirtualCore

@MainActor
struct MCPAgentPolicyTests {
    private let storage = SecuritySettingsStorage.inMemory()

    private func agent(_ team: String = "ABC1234567", id: String = "com.example.agent",
                       type: MCPAgent.Signature.Distribution = .developerID, runtime: Bool = false) -> MCPAgent {
        MCPAgent(executable: URL(filePath: "/Applications/Test.app/Contents/MacOS/Test"),
                 signature: .init(team: team, identifier: id, distribution: type), isSharedRuntime: runtime)
    }

    @Test func olderRecordsRequireApprovalAndSwitchingModesPreservesDecisions() async throws {
        try storage.store(AutomationGrants(allowsDebugSetup: true))
        var prompts = 0
        let session = SecuritySettingsSession(storage: storage) { _ in prompts += 1 }
        #expect(!session.allowsAnyMCPAgent)
        #expect(session.approvedMCPAgents.isEmpty)
        #expect(throws: Failure.self) { try session.setAllowsAnyMCPAgent(true) }
        let approved = agent()
        try await session.approveMCPAgent(approved, remember: true) { true }
        #expect(prompts == 1 && !session.isUnlocked)
        let reopened = SecuritySettingsSession(storage: storage) { _ in prompts += 1 }
        let policy = try reopened.mcpAgentPolicy()
        #expect(policy.remembers(agent()))
        #expect(!policy.remembers(agent("OTHER12345")))
        #expect(!policy.remembers(agent(id: "com.example.other")))
        #expect(!policy.remembers(agent(type: .appStore)))
        #expect(!policy.remembers(agent(runtime: true)))
        #expect(throws: Failure.self) { try reopened.revokeMCPAgent(approved) }
        try await reopened.unlock()
        try reopened.setAllowsAnyMCPAgent(true)
        #expect(try session.mcpAgentPolicy().allowsAnyAgent)
        try reopened.setAllowsAnyMCPAgent(false)
        #expect(try session.mcpAgentPolicy().remembers(approved))
        try reopened.revokeMCPAgent(approved)
        #expect(try !session.mcpAgentPolicy().remembers(approved))
        #expect(reopened.allowsDebugSetup)
        #expect(!reopened.isMCPAccessEnabled)
        #expect(prompts == 2)
    }

    @Test func temporaryAccessNeverPersistsAndCannotBecomeAnInterpreterGrant() async throws {
        let session = SecuritySettingsSession(storage: storage) { _ in Issue.record("Unexpected authentication") }
        for client in [agent(runtime: true), MCPAgent(executable: URL(filePath: "/tmp/example"))] {
            await #expect(throws: Failure.self) { try await session.approveMCPAgent(client, remember: true) { true } }
            try await session.approveMCPAgent(client, remember: false) { true }
            #expect(session.temporaryMCPAgents == [client])
            #expect(session.hasGrants)
            #expect(try storage.savedAutomationGrants() == nil)
            session.endMCPAgentSession(client.id)
            #expect(!session.hasGrants)
        }
    }

    @Test func cannotGrantAfterDisconnectOrFailedAuthentication() async throws {
        let item = agent()
        let session = SecuritySettingsSession(storage: storage) { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) { try await session.approveMCPAgent(item, remember: true) { true } }
        await #expect(throws: CancellationError.self) { try await session.approveMCPAgent(item, remember: false) { false } }
        #expect(!session.hasGrants)
        #expect(try storage.savedAutomationGrants() == nil)
    }

    @Test func revokeAllClearsTheExceptionAndBothKindsOfAccess() async throws {
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try await session.approveMCPAgent(agent(), remember: true) { true }
        try await session.approveMCPAgent(agent(id: "other"), remember: false) { true }
        try session.forgetAutomationGrants()
        #expect(!session.hasGrants)
        try session.setAllowsAnyMCPAgent(true)
        #expect(session.hasGrants)
        try session.forgetAutomationGrants()
        #expect(!session.allowsAnyMCPAgent)
        #expect(!session.hasGrants)
    }
}
