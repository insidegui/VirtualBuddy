import Foundation
import MacDebugProtocol
import Security

/// Only these operations can cross the MCP socket. In particular, there are no
/// paths, boot options, force flags, or requests that can grant access.
struct AutomationRequest: Codable, Sendable {
    enum Action: Codable, Sendable {
        case list
        case status
        case start(waitFor: StartupWait, timeout: Int)
        case waitForScreen(ScreenCondition, timeout: Int)
        case shutdown, pause, resume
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

    static let version = 3
    static let defaultTimeout = 60
    static let timeoutRange = 1...90
    var version = Self.version
    var vm: UUID?
    var action: Action
    /// Optional, self-reported display metadata. Never used to make access decisions.
    var clientName: String?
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
}

struct AutomationImage: Codable, Sendable {
    static let byteLimit = 16 * 1024 * 1024
    var width: Int
    var height: Int
    var geometry: UUID
    var fingerprint: UUID
    var byteCount: Int
}

enum AutomationReply: Codable, Sendable {
    case machines([AutomationMachine])
    case status(AutomationMachine)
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
