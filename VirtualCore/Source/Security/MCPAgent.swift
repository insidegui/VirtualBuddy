import Foundation

/// An executable identified by the host. The client's MCP initialization fields are never used here.
public struct MCPAgent: Identifiable, Codable, Equatable, Sendable {
    public struct Signature: Codable, Equatable, Sendable {
        public enum Distribution: String, Codable, Sendable {
            case developerID, appStore
        }

        public let team: String
        public let identifier: String
        public let distribution: Distribution

        public init(team: String, identifier: String, distribution: Distribution) {
            self.team = team
            self.identifier = identifier
            self.distribution = distribution
        }
    }

    public let id: UUID
    public let executable: URL
    public let developer: String?
    public let signature: Signature?
    public let isSharedRuntime: Bool

    public init(executable: URL, developer: String? = nil, signature: Signature? = nil, isSharedRuntime: Bool = false) {
        self.id = UUID()
        self.executable = executable
        self.developer = developer
        self.signature = signature
        self.isSharedRuntime = isSharedRuntime
    }

    public var canRemember: Bool { signature != nil && !isSharedRuntime }

    public var name: String {
        switch (signature?.team, signature?.identifier) {
        case ("2DC432GLL2", "codex"): "Codex"
        case ("Q6L2SF6YDW", "com.anthropic.claude-code"): "Claude Code"
        default: signature?.identifier ?? Self.displayText(executable.lastPathComponent)
        }
    }

    public var path: String { Self.displayText(executable.path) }

    private static func displayText(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? "\u{FFFD}" : $0
        }))
    }
}

public struct MCPAgentPolicy: Codable, Equatable, Sendable {
    public internal(set) var allowsAnyAgent = false
    public internal(set) var approved: [MCPAgent] = []

    public func remembers(_ agent: MCPAgent) -> Bool {
        agent.canRemember && approved.contains { $0.canRemember && $0.signature == agent.signature }
    }
}
