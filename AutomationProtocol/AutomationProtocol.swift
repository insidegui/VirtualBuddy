import Foundation
import MacDebugProtocol
import Security

/// Only Xcode setup accepts a project path, subject to the host’s folder policy.
/// No boot options, force flags or operations that change security settings.
struct AutomationRequest: Codable, Sendable {
    enum Action: Codable, Sendable {
        case debug(DebugProject, create: Bool)
        case waitForDebugRun(binding: UUID, run: UUID, timeout: Int)
        case list
        case status
        case start(waitFor: StartupWait, timeout: Int, minimized: Bool = false)
        case waitForScreen(ScreenCondition, timeout: Int)
        case shutdown, pause, resume
        case getDisplay
        case setDisplay(ControlDisplayChange)
        case resizeWindow(WindowResize)
        case screenshot
        case input(VMInput, geometry: UUID?, observe: InputObservation? = nil)
        case capture(ScreenCaptureRequest)
    }

    enum StartupWait: String, Codable, Sendable, CaseIterable {
        case running, display, interactive
    }

    enum ScreenCondition: Codable, Sendable, Equatable {
        /// With no fingerprint, vbctl compares against the first frame of the wait.
        case interactive, stable, changed(since: UUID?)
    }

    static let version = 8
    static let defaultTimeout = 60
    static let timeoutRange = 1...90

    /// CLI screen waits also accept fractional seconds.
    static func isValidScreenTimeout(_ seconds: Double) -> Bool {
        seconds > 0 && seconds <= Double(timeoutRange.upperBound)
    }

    var version = Self.version
    var vm: UUID?
    var action: Action
    /// Set only by the signed helper, outside the stdio protocol. Verified against the live socket peer.
    var parentAuditToken: Data?
}

struct ControlDisplay: Codable, Equatable, Sendable {
    var width: Int
    var height: Int
    var pixelsPerInch: Int
    var automaticallyResizes: Bool
}

struct ControlDisplayChange: Codable, Sendable {
    var width: Int?
    var height: Int?
    var pixelsPerInch: Int?
    var automaticallyResizes: Bool?

    var isEmpty: Bool { width == nil && height == nil && pixelsPerInch == nil && automaticallyResizes == nil }

    // The standalone MCP helper doesn't link VirtualCore. MCPStdioTests checks
    // these schema limits against VBDisplayDevice's live configuration ranges.
    static let widthRange = 800...6016
    static let heightRange = 600...3384
    static let ppiRange = 72...218

    var isValidUpdate: Bool {
        guard !isEmpty, (width == nil) == (height == nil) else { return false }
        if let width, !Self.widthRange.contains(width) { return false }
        if let height, !Self.heightRange.contains(height) { return false }
        if let pixelsPerInch, !Self.ppiRange.contains(pixelsPerInch) { return false }
        return true
    }
}

enum WindowResize: Codable, Equatable, Sendable {
    enum Preset: String, CaseIterable, Codable, Sendable {
        case matchDisplay = "match-display"
        case pointAccurate = "point-accurate"
        case fitScreen = "fit-screen"
    }

    case preset(Preset)
    case size(width: Int, height: Int)
}

/// Actual content dimensions in host points, excluding window chrome.
struct WindowDimensions: Codable, Equatable, Sendable {
    let width: Double
    let height: Double
    let backingScaleFactor: Double
    var minimized = false
}

struct DebugProject: Codable, Sendable {
    let workspace: String
    let scheme: String

    var valid: Bool {
        workspace.hasPrefix("/") && workspace.utf8.count < 4096 && !workspace.utf8.contains(0)
            && !workspace.split(separator: "/").contains("..")
            && !scheme.isEmpty && scheme.utf8.count <= 255 && !scheme.contains("/")
            && scheme.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

struct DebugStatus: Codable, Sendable {
    var configuration: String
    var developerFeatures: Bool
    var customLLDBCommands: Bool
    var guestConnected: Bool
    var supportsDebugging: Bool
    var debugServerAvailable: Bool?
    var scheme: String?
    var bindingID: UUID?
    var nextRunID: UUID?
    var destination = "My Mac"
    var attachDebugger = true
    var provisioning = "checkedAtLaunch"
    var created = false
    var ready = false
    var blockers = [String]()
}

struct DebugRunStatus: Codable, Sendable {
    var runID: UUID
    var phase: String
    var failedDuring: String?
    var timedOut: Bool
}

struct AutomationMachine: Codable, Sendable {
    enum Readiness: String, Codable, Sendable {
        case unavailable, running, display, interactive
    }

    enum ReadinessSource: String, Codable, Sendable {
        case guestApp, visual
    }

    var uuid: UUID
    var name: String
    var state: String
    var access: String
    var displayReady: Bool
    var guestAppConnected: Bool
    var readiness: Readiness
    var readinessSource: ReadinessSource?
    struct System: Codable, Sendable {
        var family: String
        var version: String?
        var build: String?
        var source: String?
    }
    var system: System?
    var supportsDebugging: Bool?
    var clipboardSharingEnabled: Bool?
}

struct AutomationImage: Codable, Sendable {
    static let maximumDimension = 1600
    static let byteLimit = 16 * 1024 * 1024
    var width: Int
    var height: Int
    var geometry: UUID
    var fingerprint: UUID
    var byteCount: Int
}

enum AutomationReply: Codable, Sendable {
    case debug(DebugStatus)
    case run(DebugRunStatus)
    case machines([AutomationMachine])
    case status(AutomationMachine)
    case display(ControlDisplay)
    case window(WindowDimensions)
    /// The optional PNG comes first, then any frames and video, all as raw bytes.
    case screen(AutomationMachine, AutomationImage?, timedOut: Bool, media: ScreenMedia? = nil)
    case failure(String)
}

struct AutomationFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Both programs derive the other one's identity from their own signature.
/// Never trust a bundle identifier, team, or requirement supplied by the caller.
struct AutomationEndpoint: Sendable {
    let hostID: String
    let peer: DebugPeerRequirement

    static var runtime: URL { URL(fileURLWithPath: "/private/tmp/vbctl-\(getuid())") }
    var url: URL { Self.runtime.appendingPathComponent(hostID + ".mcp.sock") }

    enum Role { case host, helper }

    init(role: Role) throws {
        var current: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &current) == errSecSuccess, let current,
              SecCodeCopyStaticCode(current, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String else {
            throw AutomationFailure("MCP requires a signed copy of VirtualBuddy.")
        }
        let suffix = ".MCP"
        let other: String
        switch role {
        case .host:
            hostID = identifier
            other = identifier + suffix
        case .helper:
            guard identifier.hasSuffix(suffix) else { throw AutomationFailure("Invalid MCP helper identity.") }
            hostID = String(identifier.dropLast(suffix.count))
            other = hostID
        }
        peer = try DebugPeerRequirement("anchor apple generic and identifier \"\(other)\" and certificate leaf[subject.OU] = \"\(team)\"")
    }
}
