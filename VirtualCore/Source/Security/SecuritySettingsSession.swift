import Foundation
import MacDebugHost
import LocalAuthentication
import ManagedPreferencesKit
import Observation

/// The only way to change the host's security settings.
///
/// Settings stay readable at all times. Granting access or changing policy requires proof of presence
/// with Touch ID or the account password. A toolbar pause temporarily masks an existing grant.
/// VM settings can also authenticate one permission change without unlocking the rest of Settings.
/// An explicit Settings unlock lasts until ``lock()``, which the settings window
/// calls when it goes away.
@MainActor @Observable
public final class SecuritySettingsSession {
    public static let shared = SecuritySettingsSession()

    public private(set) var isUnlocked = false
    @ObservationIgnored private var lockGeneration: UInt = 0
    public private(set) var tunnelLevel: ServiceTunnelSecurityLevel = .strictest
    /// How many reviewed tunnels are remembered, or `nil` when the Keychain can't be read.
    public private(set) var rememberedTunnelCount: Int?
    /// Whether the user lets `vbctl` control the app. An organization can still keep it off, see ``CommandLineAccess``.
    public private(set) var isCommandLineAccessEnabled = false

    public private(set) var isMCPAccessEnabled = false
    private var grants: AutomationGrants?
    public private(set) var temporaryMCPAgents: [MCPAgent] = []
    private var paused = Set<AutomationIdentity>()
    public enum ScreenCapture: Sendable { case observing, recording }
    private var activeCaptures = [AutomationIdentity: ScreenCapture]()

    public func activeCapture(for identity: AutomationIdentity) -> ScreenCapture? {
        activeCaptures[identity]
    }

    public func setActiveCapture(_ capture: ScreenCapture?, for identity: AutomationIdentity) {
        activeCaptures[identity] = capture
    }

    private var recentRequests = [AutomationIdentity: [AutomationActivity]]()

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
        let generation = lockGeneration
        try await authenticate("change security settings")
        try Task.checkCancellation()
        // A prompt can finish after Settings closes or the screen sleeps.
        guard generation == lockGeneration else { throw CancellationError() }
        isUnlocked = true
        reload()
    }

    public func lock() {
        lockGeneration &+= 1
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
        if !enabled { temporaryMCPAgents.removeAll() }
        SecuritySettingsLog.logger.notice("MCP access changed to \(enabled, privacy: .public)")
        reload()
        notify()
    }

    public var canReadGrants: Bool { grants != nil }
    public var hasGrants: Bool {
        grants?.machines.isEmpty == false || defaultAutomationAccess != .off || allowsDebugSetup || allowsAllProjectFolders || !projectFolders.isEmpty
            || allowsAnyMCPAgent || !approvedMCPAgents.isEmpty || !temporaryMCPAgents.isEmpty
    }

    public var allowsAnyMCPAgent: Bool { grants?.agentPolicy?.allowsAnyAgent == true }
    public var approvedMCPAgents: [MCPAgent] { grants?.agentPolicy?.approved ?? [] }

    /// Authorization reads the Keychain again. A read error must never fall back to unrestricted access.
    public func mcpAgentPolicy() throws -> MCPAgentPolicy {
        try storage.automationGrants().agentPolicy ?? MCPAgentPolicy()
    }

    public func setAllowsAnyMCPAgent(_ enabled: Bool) throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        var policy = current.agentPolicy ?? MCPAgentPolicy()
        policy.allowsAnyAgent = enabled
        current.agentPolicy = policy
        try storage.store(current)
        temporaryMCPAgents.removeAll()
        reload()
        notify()
    }

    /// A consent window outside Settings can authorize one change without unlocking Settings.
    public func approveMCPAgent(_ agent: MCPAgent, remember: Bool, whileConnected: @MainActor () -> Bool) async throws {
        if remember {
            guard agent.canRemember else { throw Failure("This agent can only connect once.") }
            if !isUnlocked {
                try await authenticate("always allow this agent to use VirtualBuddy")
            }
        }
        try Task.checkCancellation()
        guard whileConnected() else { throw CancellationError() }
        var current = try storage.automationGrants()
        var policy = current.agentPolicy ?? MCPAgentPolicy()
        guard !policy.allowsAnyAgent, !policy.remembers(agent) else { return }
        if remember {
            policy.approved.append(agent)
            current.agentPolicy = policy
            try storage.store(current)
            temporaryMCPAgents.removeAll { $0.signature == agent.signature }
            reload()
        } else if !temporaryMCPAgents.contains(agent) {
            temporaryMCPAgents.append(agent)
        }
    }

    public func endMCPAgentSession(_ id: UUID) {
        temporaryMCPAgents.removeAll { $0.id == id }
    }

    public func revokeMCPAgent(_ agent: MCPAgent) throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        if current.agentPolicy?.approved.contains(where: { $0.id == agent.id }) == true {
            current.agentPolicy?.approved.removeAll { $0.id == agent.id }
            try storage.store(current)
        }
        endMCPAgentSession(agent.id)
        reload()
        notify()
    }

    public func permission(for vm: VBVirtualMachine) -> VMAccess {
        guard let identity = try? AutomationIdentity(vm) else { return .off }
        return permission(for: identity)
    }

    /// The level the user approved, independent of temporary pauses.
    public func permission(for identity: AutomationIdentity) -> VMAccess {
        grants?.grant(for: identity)?.access ?? .off
    }

    /// Enforcement always reads the host's current record. The observable copy is for UI only.
    public func effectiveAccess(for identity: AutomationIdentity) -> VMAccess {
        guard !paused.contains(identity), let grant = try? storage.automationGrants().grant(for: identity),
              !grant.suspended else { return .off }
        return grant.access
    }

    public var allowsDebugSetup: Bool { grants?.allowsDebugSetup == true }
    public var allowsAllProjectFolders: Bool { grants?.allowsAllProjectFolders == true }
    public var projectFolders: [DebugProjectFolder] { grants?.projectFolders ?? [] }

    /// Read the current policy for every setup, launch and run-status request.
    public func debugProjectScope(for file: URL) -> DebugProjectScope? {
        guard let current = try? storage.automationGrants(), current.allowsDebugSetup == true else { return nil }
        if current.allowsAllProjectFolders == true {
            return DebugProjectScope.all.contains(file) ? .all : nil
        }
        return current.projectFolders?.first { $0.contains(file) }.map(DebugProjectScope.selected)
    }

    public func setDebugSetupEnabled(_ enabled: Bool) async throws {
        try await updateDebugAccess { $0.allowsDebugSetup = enabled }
    }

    public func setAllowsAllProjectFolders(_ allowed: Bool) async throws {
        try await updateDebugAccess { $0.allowsAllProjectFolders = allowed }
    }

    public func addProjectFolder(_ directory: URL) async throws {
        let folder = try DebugProjectFolder(directory)
        try await updateDebugAccess { current in
            guard try DebugProjectFolder(directory) == folder else { throw Failure("Choose the folder again.") }
            current.projectFolders = (current.projectFolders ?? []).filter { $0.url != folder.url } + [folder]
        }
    }

    public func removeProjectFolder(_ folder: DebugProjectFolder) async throws {
        try await updateDebugAccess { $0.projectFolders?.removeAll { $0 == folder } }
    }

    private func updateDebugAccess(_ change: (inout AutomationGrants) throws -> Void) async throws {
        try await unlock()
        try Task.checkCancellation()
        try requireUnlocked()
        var current = try storage.automationGrants()
        try change(&current)
        try storage.store(current)
        reload()
        notify()
    }

    public enum AutomationReview {
        case notShown
        case confirmed
        case dontShowAgain
    }

    public var skipsAutomationConfirmation: Bool { grants?.skipConfirmation == true }

    public func restoreAutomationConfirmations() throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        current.skipConfirmation = nil
        try storage.store(current)
        reload()
    }

    /// Changing an individual VM from its own window must never unlock unrelated security settings.
    /// Check the target and the permission again after the review and authentication prompts.
    public func changeAutomationAccess(
        _ access: VMAccess, for identity: AutomationIdentity, replacing previous: VMAccess,
        in library: VMLibraryController, authenticateIfLocked: Bool, review: AutomationReview = .notShown
    ) async throws {
        if !isUnlocked {
            guard authenticateIfLocked else { throw Failure("Unlock Security settings to make changes.") }
            try await authenticate("change automation access for this virtual machine")
        }
        try Task.checkCancellation()
        guard let vm = library.virtualMachines.first(where: { $0.uuid == identity.uuid }),
              !library.hasIdentifierConflict(vm), try AutomationIdentity(vm) == identity else {
            throw Failure("The virtual machine changed. Review it again.")
        }
        var current = try storage.automationGrants()
        guard (current.grant(for: identity)?.access ?? .off) == previous else {
            reload()
            throw Failure("The automation permission changed. Review it again.")
        }
        if access.isIncrease(from: previous) {
            try validateIncrease(review, in: &current)
        }
        try saveAccess(access, for: [identity], in: current)
    }

    private var automationEnabled: Bool {
        let preferences = VirtualBuddyManagedPreferences.schema.reader()
        if CommandLineAccess.isEnabled(storage: storage, preferences: preferences) { return true }
        guard #available(macOS 15, *) else { return false }
        return MCPAccess.isEnabled(storage: storage, preferences: preferences)
    }

    private func validateIncrease(_ review: AutomationReview, in current: inout AutomationGrants) throws {
        // Either switch or the managed policy can change while a sheet is open.
        guard automationEnabled else {
            throw Failure("Turn on MCP or command-line access in Security settings first.")
        }
        guard review != .notShown || current.skipConfirmation == true else {
            reload()
            throw Failure("Review this permission change before granting access.")
        }
        if review == .dontShowAgain { current.skipConfirmation = true }
    }

    /// Capture the exact set shown in Settings, including each of its previous permissions.
    public struct AutomationBatch: Equatable {
        fileprivate let permissions: [AutomationIdentity: VMAccess]
        public let skippedCount: Int

        public func changesAccess(to access: VMAccess) -> Bool {
            permissions.values.contains { $0 != access }
        }

        public func increasesAccess(to access: VMAccess) -> Bool {
            permissions.values.contains { access.isIncrease(from: $0) }
        }

        public func increasesAccess(to access: VMAccess, for identity: AutomationIdentity) -> Bool {
            permissions[identity].map { access.isIncrease(from: $0) } ?? false
        }
    }

    public func automationBatch(in library: VMLibraryController) -> AutomationBatch {
        automationBatch(in: library, grants: grants)
    }

    private func automationBatch(in library: VMLibraryController, grants: AutomationGrants?) -> AutomationBatch {
        var permissions = [AutomationIdentity: VMAccess]()
        for vm in library.virtualMachines where !library.hasIdentifierConflict(vm) {
            guard let identity = try? AutomationIdentity(vm) else { continue }
            permissions[identity] = grants?.grant(for: identity)?.access ?? .off
        }
        return AutomationBatch(permissions: permissions, skippedCount: library.virtualMachines.count - permissions.count)
    }

    public func changeAutomationAccess(_ access: VMAccess, for batch: AutomationBatch,
                                       in library: VMLibraryController, review: AutomationReview = .notShown) throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        guard batch == automationBatch(in: library, grants: current) else {
            reload()
            throw Failure("The library or its permissions changed. Review them again.")
        }
        if batch.increasesAccess(to: access) { try validateIncrease(review, in: &current) }
        let changes = batch.permissions.compactMap { $0.value != access ? $0.key : nil }
        guard !changes.isEmpty else { return }
        try saveAccess(access, for: changes, in: current)
    }

    public var defaultAutomationAccess: VMAccess { grants?.defaultAccess ?? .off }

    public func changeDefaultAutomationAccess(_ access: VMAccess, replacing previous: VMAccess,
                                              review: AutomationReview = .notShown) throws {
        try requireUnlocked()
        var current = try storage.automationGrants()
        guard (current.defaultAccess ?? .off) == previous else {
            reload()
            throw Failure("The default permission changed. Review it again.")
        }
        if access.isIncrease(from: previous) { try validateIncrease(review, in: &current) }
        current.defaultAccess = access == .off ? nil : access
        try storage.store(current)
        reload()
    }

    /// Called only by the library's creation paths. Discovering a bundle never grants it access.
    func applyAutomationDefault(to vm: VBVirtualMachine, in library: VMLibraryController) throws {
        let current = try storage.automationGrants()
        guard let access = current.defaultAccess, access != .off, automationEnabled,
              current.machines[vm.uuid] == nil, !library.hasIdentifierConflict(vm),
              let listed = library.virtualMachines.first(where: { $0.uuid == vm.uuid }) else { return }
        let identity = try AutomationIdentity(vm)
        guard try AutomationIdentity(listed) == identity else { return }
        try saveAccess(access, for: [identity], in: current)
    }

    public func setAccess(_ access: VMAccess, for identity: AutomationIdentity) throws {
        try requireUnlocked()
        try saveAccess(access, for: [identity], in: storage.automationGrants())
    }

    private func saveAccess(_ access: VMAccess, for identities: [AutomationIdentity], in grants: AutomationGrants) throws {
        var current = grants
        for identity in identities {
            let legacyPause = grants.grant(for: identity)?.suspended ?? false
            current.machines[identity.uuid] = access == .off ? nil : .init(identity: identity, access: access, suspended: legacyPause)
        }
        // Commit the batch before touching in-memory state or waking the automation servers.
        try storage.store(current)
        for identity in identities {
            if let previous = grants.machines[identity.uuid], access == .off || previous.identity != identity {
                paused.remove(previous.identity)
                recentRequests[previous.identity] = nil
            }
        }
        SecuritySettingsLog.logger.notice("VM automation permission changed to \(access.rawValue, privacy: .public)")
        reload()
        notify()
    }

    public func forgetAutomationGrants() throws {
        try requireUnlocked()
        try storage.store(AutomationGrants())
        temporaryMCPAgents.removeAll()
        paused.removeAll()
        recentRequests.removeAll()
        SecuritySettingsLog.logger.notice("Cleared all VM automation permissions")
        reload()
        notify()
    }

    public func recentAutomationRequests(for identity: AutomationIdentity) -> [AutomationActivity] {
        recentRequests[identity] ?? []
    }

    public func recordAutomationRequest(_ operation: AutomationActivity.Operation, from source: AutomationActivity.Source, for identity: AutomationIdentity) {
        let activity = AutomationActivity(operation, from: source)
        var history = recentRequests[identity] ?? []
        history.insert(activity, at: 0)
        let kind = history.indices.filter { history[$0].operation.changesMachine == operation.changesMachine }
        if kind.count > AutomationActivity.historyLimit, let oldest = kind.last { history.remove(at: oldest) }
        recentRequests[identity] = history

        // The history is gone when the app quits. The log keeps the same metadata, and nothing else.
        let client: String
        switch activity.source {
        case .virtualBuddy: client = "VirtualBuddy"
        case .commandLine: client = "vbctl"
        case .mcp(let name): client = name.map { "MCP (\($0))" } ?? "MCP"
        }
        SecuritySettingsLog.logger.notice("Automation request \(String(describing: operation), privacy: .public) from \(client, privacy: .public) for virtual machine \(identity.uuid.uuidString, privacy: .public)")
    }

    public func isAutomationPaused(for identity: AutomationIdentity) -> Bool {
        paused.contains(identity) || grants?.grant(for: identity)?.suspended == true
    }

    /// A user action doesn't need an external grant, but must stop even if the user
    /// pauses and resumes automation between two observations of the guest.
    public func automationPauseCheck(for identity: AutomationIdentity) -> @MainActor () throws -> Void {
        var interrupted = isAutomationPaused(for: identity)
        let observation = observeChanges { [weak self] in
            if self?.isAutomationPaused(for: identity) == true { interrupted = true }
        }
        return { [self, observation] in
            // Keep observing for the lifetime of this operation only.
            defer { withExtendedLifetime(observation) {} }
            guard !interrupted, try storage.automationGrants().grant(for: identity)?.suspended != true else {
                throw Failure("Automation was paused for this virtual machine.")
            }
        }
    }

    public func pauseAutomation(for identity: AutomationIdentity) {
        guard permission(for: identity) != .off, paused.insert(identity).inserted else { return }
        notify()
    }

    public func resumeAutomation(for identity: AutomationIdentity) throws {
        // Re-read the exact grant. A stale window must never reinstate revoked access.
        var current = try storage.automationGrants()
        guard let grant = current.grant(for: identity), grant.access != .off else {
            reload()
            throw Failure("This virtual machine no longer has automation access.")
        }
        if grant.suspended {
            // Migrate a pause from the old toolbar only when the user chooses Resume.
            current.machines[identity.uuid]?.suspended = false
            try storage.store(current)
        }
        paused.remove(identity)
        grants = current
        notify()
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
        guard isUnlocked else { throw Failure("Unlock Security settings to make changes.") }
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
