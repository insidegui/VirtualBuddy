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

    @Test func nestedHelperUsesItsOwnIdentifierAndTheDesktopIcon() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let desktop = root.appending(path: "Coding.app")
        let helper = desktop.appending(path: "Contents/Resources/Agent.app")
        for app in [desktop, helper] {
            let contents = app.appending(path: "Contents")
            let name = app.deletingPathExtension().lastPathComponent
            try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
            let info = ["CFBundleExecutable": name, "CFBundlePackageType": "APPL",
                        "CFBundleIdentifier": "com.example.\(name)", "CFBundleIconFile": "\(name).icns"]
            try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
            try Data().write(to: contents.appending(path: "MacOS/\(name)"))
        }

        let client = MCPAgent(executable: helper.appending(path: "Contents/MacOS/Agent"), signature: agent().signature)
        let info = await client.applicationInfo()
        #expect(client.displayName == "Agent")
        #expect(info.bundleIdentifier == "com.example.Agent")
        #expect(info.iconURL.path == desktop.path)
        #expect(client.name == "com.example.agent")
    }

    @Test func standaloneAgentDoesNotInheritAnAppByName() async {
        let executable = URL(filePath: "/usr/local/bin/claude")
        let client = MCPAgent(executable: executable, signature: agent(id: "com.anthropic.claude-code").signature)
        let info = await client.applicationInfo()
        #expect(client.displayName == "claude")
        #expect(info.bundleIdentifier == nil)
        #expect(info.iconURL == executable)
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
