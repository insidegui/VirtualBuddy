import AppKit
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

    /// Some signed helpers are installed separately from their desktop app.
    private var recognizedApp: (agentName: String, bundleIdentifier: String)? {
        switch (signature?.team, signature?.identifier) {
        case ("2DC432GLL2", "codex"): ("Codex", "com.openai.codex")
        case ("Q6L2SF6YDW", "com.anthropic.claude-code"): ("Claude Code", "com.anthropic.claudefordesktop")
        default: nil
        }
    }

    public var name: String { recognizedApp?.agentName ?? signature?.identifier ?? executableName }

    /// The settings list shows the identifier separately from the program name.
    public var displayName: String { recognizedApp?.agentName ?? executableName }

    private var executableName: String { Self.displayText(executable.lastPathComponent) }

    /// Best-effort presentation only. Authorization always uses the original process and signature.
    @concurrent public func applicationInfo() async -> (bundleIdentifier: String?, iconURL: URL) {
        var directory = executable.deletingLastPathComponent()
        var identifier: String?
        var enclosingApp: URL?
        var appWithIcon: URL?
        while directory.pathComponents.count > 1 {
            if directory.pathExtension.lowercased() == "app", let app = Bundle(url: directory) {
                // An embedded helper can have its own bundle ID but use the outer app’s icon.
                if app.executableURL?.path == executable.path {
                    identifier = app.bundleIdentifier.map(Self.displayText)
                }
                enclosingApp = directory
                if app.infoDictionary?["CFBundleIconFile"] != nil || app.infoDictionary?["CFBundleIconName"] != nil {
                    appWithIcon = directory
                }
            }
            directory.deleteLastPathComponent()
        }

        let iconURL = appWithIcon
            ?? recognizedApp.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleIdentifier) }
            ?? enclosingApp
            ?? executable
        return (identifier, iconURL)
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
