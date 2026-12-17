import Foundation

/// Metadata for one authorized request. Never retain arguments, images or results.
public struct AutomationActivity: Identifiable, Equatable, Sendable {
    public enum Operation: Sendable {
        case list, status, start, shutdown, pause, resume
        case screenshot, waitForScreen, key, type, move, click, drag, scroll
    }

    public enum Source: Equatable, Sendable {
        case commandLine
        case mcp(clientName: String?)
    }

    public let id = UUID()
    public let date = Date()
    public let operation: Operation
    public let source: Source

    public init(_ operation: Operation, from source: Source) {
        self.operation = operation
        switch source {
        case .commandLine:
            self.source = .commandLine
        case .mcp(let clientName):
            // MCP names come from the client. Keep them single-line and bounded even
            // for composed characters, and exclude control and direction overrides.
            let scalars = (clientName ?? "").unicodeScalars.prefix(64).filter {
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
            }
            let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
            self.source = .mcp(clientName: name.isEmpty ? nil : name)
        }
    }
}
