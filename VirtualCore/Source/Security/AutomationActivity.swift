import Foundation

/// Metadata for one authorized request. Never retain arguments, images or results.
public struct AutomationActivity: Identifiable, Equatable, Sendable {
    public enum Operation: Sendable {
        case debugStatus, setupDebugging, waitForDebugRun
        case list, status, start, shutdown, pause, resume, getDisplay, setDisplay, resizeWindow
        case screenshot, waitForScreen, observeScreen, recordScreen, key, type, move, click, drag, scroll

        /// Whether the request can change the virtual machine, as opposed to observing it.
        public var changesMachine: Bool {
            switch self {
            case .debugStatus, .waitForDebugRun, .list, .status, .getDisplay, .screenshot, .waitForScreen, .observeScreen, .recordScreen: false
            case .setupDebugging, .start, .shutdown, .pause, .resume, .setDisplay, .resizeWindow, .key, .type, .move, .click, .drag, .scroll: true
            }
        }
    }

    /// How many requests of each kind are kept for a virtual machine. Requests that observe it are
    /// counted apart from the ones that change it, so that a burst of them can't push those out of the history.
    public static let historyLimit = 50

    public enum Source: Equatable, Sendable {
        case virtualBuddy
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
        case .virtualBuddy, .commandLine:
            self.source = source
        case .mcp(let clientName):
            // The host supplies the verified signing identity, never the MCP client's display name.
            // Bound the text and strip control characters before displaying or logging it.
            let scalars = (clientName ?? "").unicodeScalars.prefix(64).filter {
                !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
            }
            let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
            self.source = .mcp(clientName: name.isEmpty ? nil : name)
        }
    }
}
