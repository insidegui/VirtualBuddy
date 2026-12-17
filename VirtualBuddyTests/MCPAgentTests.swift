import Foundation
import Testing
@testable import VirtualBuddy
@testable import VirtualCore

@MainActor
struct MCPAgentTests {
    @Test func recognizesSharedRuntimesAndRejectsMalformedRequirements() {
        for name in ["python3.14", "org.python.python", "node", "io.nodejs.node", "com.apple.bash", "Bun", "electron"] {
            #expect(MCPAgentIdentity.isSharedRuntime(name))
        }
        #expect(!MCPAgentIdentity.isSharedRuntime("com.anthropic.claude-code"))
        #expect(!MCPAgentIdentity.isSharedRuntime("codex"))
        #expect(MCPAgentIdentity.requirement(for: .init(team: "ABC1234567", identifier: "agent", distribution: .developerID)) != nil)
        #expect(MCPAgentIdentity.requirement(for: .init(team: "ABC1234567", identifier: "agent\" or true", distribution: .developerID)) == nil)
        #expect(MCPAgentConnection(peer: audit_token_t(), parent: Data([1])) == nil)
    }

    /// Use real process tokens so a PID-only or stale attribution fails these checks.
    private func withHelper(_ body: (MCPAgentConnection) async throws -> Void) async throws {
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/cat")
        let pipe = Pipe()
        helper.standardInput = pipe
        try helper.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            helper.waitUntilExit()
        }
        let token = try #require(MCPProcess.token(for: helper.processIdentifier))
        let peer = token.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let parent = try #require(MCPProcess.token(for: getpid()))
        let key = try #require(MCPAgentConnection(peer: peer, parent: parent))
        #expect(key.isCurrent)
        let wrong = try #require(MCPAgentConnection(peer: peer, parent: token))
        #expect(!wrong.isCurrent)
        try await body(key)
    }

    @Test func permissionFollowsOneHelperAndIsRevocable() async throws {
        let session = SecuritySettingsSession(storage: .inMemory()) { _ in }
        try await session.unlock()
        var prompts = 0
        let authorizer = MCPAgentAuthorizer(session: session) { _ in
            prompts += 1
            await Task.yield()
            return .once
        }
        defer { authorizer.reset() }
        await #expect(throws: AutomationFailure.self) { try await authorizer.authorize(nil) }
        try await withHelper { first in
            async let a = authorizer.authorize(first)
            async let b = authorizer.authorize(first)
            let results = try await [a, b]
            #expect(prompts == 1)
            #expect(results.allSatisfy { authorizer.permits($0) })
            try await self.withHelper { second in
                let other = try await authorizer.authorize(second)
                #expect(prompts == 2)
                let agent = try #require(results.first?.agent)
                try session.revokeMCPAgent(agent)
                #expect(results.allSatisfy { !authorizer.permits($0) })
                #expect(authorizer.permits(other))
            }
        }
        try session.setAllowsAnyMCPAgent(true)
        let any = try await authorizer.authorize(nil)
        #expect(authorizer.permits(any))
        try session.setAllowsAnyMCPAgent(false)
        #expect(!authorizer.permits(any))
        #expect(prompts == 2)
    }

    @Test func disconnectWhileReviewingCancelsApproval() async throws {
        let session = SecuritySettingsSession(storage: .inMemory()) { _ in }
        let (events, review) = AsyncStream<Void>.makeStream()
        let authorizer = MCPAgentAuthorizer(session: session) { _ in
            review.yield()
            try? await Task.sleep(for: .seconds(5))
            #expect(Task.isCancelled)
            return .once
        }
        defer { authorizer.reset() }
        var pending: Task<MCPAgentAuthorizer.Access, Error>?
        try await withHelper { key in
            pending = Task {
                defer { review.finish() }
                return try await authorizer.authorize(key)
            }
            var iterator = events.makeAsyncIterator()
            #expect(await iterator.next() != nil)
            // Closing the helper here must dismiss the pending prompt.
        }
        let task = try #require(pending)
        await #expect(throws: AutomationFailure.self) { try await task.value }
        #expect(!session.hasGrants)
    }

    @Test func denialTemporarilySuppressesRepeatedPrompts() async throws {
        let session = SecuritySettingsSession(storage: .inMemory()) { _ in }
        var prompts = 0
        let authorizer = MCPAgentAuthorizer(session: session) { _ in
            prompts += 1
            return .deny
        }
        defer { authorizer.reset() }
        try await withHelper { key in
            for _ in 0..<2 {
                await #expect(throws: AutomationFailure.self) { try await authorizer.authorize(key) }
            }
            #expect(prompts == 1)
            #expect(!session.hasGrants)
        }
    }
}
