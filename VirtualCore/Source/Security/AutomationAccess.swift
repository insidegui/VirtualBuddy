import Foundation
import MacDebugHost
import ManagedPreferencesKit
import OSLog

public enum VMAccess: String, Codable, CaseIterable, Sendable {
    case off, view, control

    public func isIncrease(from previous: VMAccess) -> Bool {
        self != .off && !previous.allows(self)
    }

    public func allows(_ required: VMAccess) -> Bool {
        self == .control || (self == .view && required == .view)
    }
}

/// The directory's identity prevents an out-of-band copy from inheriting access.
/// The VM identifier prevents reassignment from transferring it to another VM.
public struct AutomationIdentity: Codable, Hashable, Sendable {
    public let uuid: UUID
    let directory: String

    public init(_ vm: VBVirtualMachine) throws {
        uuid = vm.uuid
        directory = try vm.approvalBundleIdentity()
    }
}

struct AutomationGrants: Codable, Equatable {
    struct Grant: Codable, Equatable {
        var identity: AutomationIdentity
        var access: VMAccess
        /// Older builds stored toolbar suspensions here. Only an explicit resume clears one.
        var suspended: Bool
    }

    // A missing value in an existing record keeps the confirmation sheet enabled.
    var skipConfirmation: Bool?
    /// A creation-time preference, never a fallback for missing or revoked grants.
    var defaultAccess: VMAccess?
    var allowsDebugSetup: Bool?
    /// Missing in older records, which always require explicit folder approval.
    var allowsAllProjectFolders: Bool?
    var projectFolders: [DebugProjectFolder]?
    // Existing installations start in approval mode with no trusted agents.
    var agentPolicy: MCPAgentPolicy?
    var version = 1
    var machines = [UUID: Grant]()

    func grant(for identity: AutomationIdentity) -> Grant? {
        guard let grant = machines[identity.uuid], grant.identity == identity else { return nil }
        return grant
    }
}

extension SecuritySettingsStorage {
    func isMCPAccessEnabled() -> Bool {
        (try? savedMCPAccess()) == Data("Enabled".utf8)
    }

    func automationGrants() throws -> AutomationGrants {
        guard let data = try savedAutomationGrants() else { return AutomationGrants() }
        let grants = try PropertyListDecoder().decode(AutomationGrants.self, from: data)
        guard grants.version == 1, grants.machines.allSatisfy({ $0.key == $0.value.identity.uuid }) else {
            throw Failure("The saved automation permissions are invalid.")
        }
        return grants
    }

    func store(_ grants: AutomationGrants) throws {
        try saveAutomationGrants(PropertyListEncoder().encode(grants))
    }
}

public enum MCPAccess {
    public static var isEnabled: Bool {
        if #available(macOS 15, *) {
            return isEnabled(storage: .keychain, preferences: VirtualBuddyManagedPreferences.schema.reader())
        }
        return false
    }

    static func isEnabled(storage: SecuritySettingsStorage, preferences: VirtualBuddyManagedPreferences.Reader) -> Bool {
        !preferences.value(for: .disableCommandLineAccess, default: false)
            && !preferences.value(for: .disableMCPAccess, default: false)
            && storage.isMCPAccessEnabled()
    }
}

/// Wake the host for individual permission changes even if neither global switch changed.
@MainActor
public final class AutomationAccessMonitor {
    private var observations: [Any] = []

    public convenience init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.init(session: .shared, reader: VirtualBuddyManagedPreferences.schema.reader(), onChange: onChange)
    }

    init(session: SecuritySettingsSession, reader: VirtualBuddyManagedPreferences.Reader,
         onChange: @escaping @MainActor @Sendable () -> Void) {
        observations.append(session.observeChanges(onChange))
        for key in [VirtualBuddyManagedPreferences.Preference<Bool>.disableCommandLineAccess, .disableMCPAccess] {
            // The defaults store reports every write, including window state during launch.
            // Only a real policy change should interrupt an agent approval or a running request.
            var previous = reader.value(for: key, default: false)
            if let observer = reader.observeChanges(for: key, handler: {
                let current = reader.value(for: key, default: false)
                guard current != previous else { return }
                previous = current
                onChange()
            }) {
                observations.append(observer)
            }
        }
    }
}
