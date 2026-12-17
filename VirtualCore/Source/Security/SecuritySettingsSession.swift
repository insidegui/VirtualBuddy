import Foundation
import LocalAuthentication
import Observation

/// The only way to change the host's security settings.
///
/// Settings stay readable at all times. Granting access or changing policy requires proof of presence
/// with Touch ID or the account password. Emergency suspension can only remove access.
/// The proof lasts until ``lock()``, which the settings window
/// calls when it goes away.
@MainActor @Observable
public final class SecuritySettingsSession {
    public static let shared = SecuritySettingsSession()

    public private(set) var isUnlocked = false
    public private(set) var tunnelLevel: ServiceTunnelSecurityLevel = .strictest
    /// How many reviewed tunnels are remembered, or `nil` when the Keychain can't be read.
    public private(set) var rememberedTunnelCount: Int?
    /// Whether the user lets `vbctl` control the app. An organization can still keep it off, see ``CommandLineAccess``.
    public private(set) var isCommandLineAccessEnabled = false

    public private(set) var isMCPAccessEnabled = false
    private var grants: AutomationGrants?
    private var suspended = Set<UUID>()
    public private(set) var lastAutomationActivity = [UUID: Date]()

    @ObservationIgnored private let storage: SecuritySettingsStorage
    @ObservationIgnored private let authenticate: @MainActor (_ reason: String) async throws -> Void
    @ObservationIgnored private var observers: [UUID: @MainActor () -> Void] = [:]

    public convenience init() {
        self.init(storage: .keychain, authenticate: Self.authenticateDeviceOwner)
    }

    init(storage: SecuritySettingsStorage, authenticate: @escaping @MainActor (_ reason: String) async throws -> Void) {
        self.storage = storage
        self.authenticate = authenticate
        reload()
    }

    #if DEBUG
    /// Keeps its settings in memory and unlocks without asking, for previews.
    public static func preview(commandLineAccess: Bool = false, mcpAccess: Bool = false) -> SecuritySettingsSession {
        let storage = SecuritySettingsStorage.inMemory()
        try? storage.setCommandLineAccessEnabled(commandLineAccess)
        if mcpAccess { try? storage.saveMCPAccess(Data("Enabled".utf8)) }
        return SecuritySettingsSession(storage: storage, authenticate: { _ in })
    }
    #endif

    private static func authenticateDeviceOwner(reason: String) async throws {
        let context = LAContext()
        // Each unlock asks again rather than riding on a recent Touch ID match elsewhere.
        context.touchIDAuthenticationAllowableReuseDuration = 0
        try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }

    /// Asks the user to prove they're present. Throws when they cancel or can't.
    public func unlock() async throws {
        guard !isUnlocked else { return }
        try await authenticate("change security settings")
        isUnlocked = true
        reload()
    }

    public func lock() {
        isUnlocked = false
    }

    /// Reads the settings again, for showing what's saved right now.
    public func reload() {
        tunnelLevel = storage.tunnelLevel()
        rememberedTunnelCount = try? storage.rememberedTunnelCount()
        isCommandLineAccessEnabled = storage.isCommandLineAccessEnabled()
        isMCPAccessEnabled = storage.isMCPAccessEnabled()
        grants = try? storage.automationGrants()
    }

    public func setMCPAccessEnabled(_ enabled: Bool) throws {
        try requireUnlocked()
        try storage.saveMCPAccess(enabled ? Data("Enabled".utf8) : Data())
        SecuritySettingsLog.logger.notice("MCP access changed to \(enabled, privacy: .public)")
        reload()
        notify()
    }

    public var canReadGrants: Bool { grants != nil }
    public var hasGrants: Bool { grants?.machines.isEmpty == false }

    public func permission(for vm: VBVirtualMachine) -> VMAccess {
        guard let identity = try? AutomationIdentity(vm), !suspended.contains(vm.uuid) else { return .off }
        return grants?.access(for: identity) ?? .off
    }

    /// Enforcement always reads the host's current record. The observable copy is for UI only.
    public func effectiveAccess(for identity: AutomationIdentity) -> VMAccess {
        guard !suspended.contains(identity.uuid) else { return .off }
        return (try? storage.automationGrants().access(for: identity)) ?? .off
    }

    public func setAccess(_ access: VMAccess, for identity: AutomationIdentity) throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        current.machines[identity.uuid] = access == .off ? nil : .init(identity: identity, access: access, suspended: false)
        try storage.store(current)
        suspended.remove(identity.uuid)
        SecuritySettingsLog.logger.notice("VM automation permission changed to \(access.rawValue, privacy: .public)")
        reload()
        notify()
    }

    public func forgetAutomationGrants() throws {
        try requireUnlocked()
        try storage.store(AutomationGrants())
        suspended.removeAll()
        SecuritySettingsLog.logger.notice("Cleared all VM automation permissions")
        reload()
        notify()
    }

    public func recordAutomationActivity(for id: UUID) {
        lastAutomationActivity[id] = Date()
    }

    public func isSuspended(_ id: UUID) -> Bool {
        suspended.contains(id) || grants?.machines[id]?.suspended == true
    }

    /// Emergency stop can only reduce access. Even a failed write stops this process immediately.
    public func suspendAutomation(for id: UUID) throws {
        suspended.insert(id)
        defer {
            reload()
            notify()
        }
        var current = try storage.automationGrants()
        current.machines[id]?.suspended = true
        try storage.store(current)
        SecuritySettingsLog.logger.notice("Suspended VM automation")
    }

    public func setCommandLineAccessEnabled(_ enabled: Bool) throws {
        try requireUnlocked()
        try storage.setCommandLineAccessEnabled(enabled)
        reload()
        notify()
    }

    public func setTunnelLevel(_ level: ServiceTunnelSecurityLevel) throws {
        try requireUnlocked()
        try storage.setTunnelLevel(level)
        reload()
        notify()
    }

    public func forgetRememberedTunnels() throws {
        try requireUnlocked()
        try storage.forgetTunnels()
        reload()
        notify()
    }

    private func requireUnlocked() throws {
        guard isUnlocked else { throw Failure("Unlock the security settings before changing them.") }
    }

    private func notify() {
        for observer in observers.values { observer() }
    }

    /// Calls the handler after a setting changed, for as long as the returned token is kept.
    func observeChanges(_ handler: @escaping @MainActor () -> Void) -> SecuritySettingsObservation {
        let id = UUID()
        observers[id] = handler
        return SecuritySettingsObservation { [weak self] in
            Task { @MainActor in self?.observers[id] = nil }
        }
    }
}

final class SecuritySettingsObservation: Sendable {
    private let cancel: @Sendable () -> Void

    init(cancel: @escaping @Sendable () -> Void) { self.cancel = cancel }

    deinit { cancel() }
}
