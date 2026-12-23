import Foundation
import MacDebugHost
import Testing
@testable import VirtualCore

@MainActor
struct AutomationAccessTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let storage = SecuritySettingsStorage.inMemory()

    @Test func projectSetupSharesTheSettingsUnlockUntilLocked() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var prompts = 0
        let session = SecuritySettingsSession(storage: storage) { _ in prompts += 1 }
        let project = root.resolvingSymlinksInPath().appendingPathComponent("App.xcodeproj")
        #expect(session.debugProjectScope(for: project) == nil)
        try await session.setDebugSetupEnabled(true)
        #expect(session.debugProjectScope(for: project) == nil)
        try await session.addProjectFolder(root)
        try await session.unlock()
        #expect(prompts == 1)
        #expect(session.isUnlocked)
        let approval = try #require(session.projectFolders.first)
        #expect(session.debugProjectScope(for: project) == .selected(approval))
        #expect(session.debugProjectScope(for: root.deletingLastPathComponent().appendingPathComponent("App.xcodeproj")) == nil)
        session.lock()
        try await session.removeProjectFolder(approval)
        #expect(prompts == 2)
        #expect(session.debugProjectScope(for: project) == nil)
        #expect(!session.isMCPAccessEnabled)
        #expect(session.hasGrants)
        try await session.unlock()
        try session.forgetAutomationGrants()
        #expect(!session.hasGrants)
        #expect(!session.allowsDebugSetup)
    }

    @Test func allProjectFoldersIsOptInAndPreservesTheSelectedFolders() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let selected = root.appendingPathComponent("Selected.xcodeproj")
        let other = root.deletingLastPathComponent().appendingPathComponent("Other.xcodeproj")
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try await session.addProjectFolder(root)
        try await session.setDebugSetupEnabled(true)
        #expect(!session.allowsAllProjectFolders)
        #expect(session.debugProjectScope(for: other) == nil)
        try await session.setAllowsAllProjectFolders(true)
        let reopened = SecuritySettingsSession(storage: storage) { _ in }
        #expect(reopened.allowsAllProjectFolders)
        #expect(reopened.debugProjectScope(for: other) == .all)
        #expect(!reopened.isMCPAccessEnabled)
        #expect(!reopened.isUnlocked)
        try await reopened.setDebugSetupEnabled(false)
        #expect(session.debugProjectScope(for: other) == nil)
        try await reopened.setDebugSetupEnabled(true)
        try await reopened.setAllowsAllProjectFolders(false)
        #expect(session.debugProjectScope(for: other) == nil)
        #expect(session.debugProjectScope(for: selected) != nil)
        #expect(reopened.projectFolders == session.projectFolders)
        try await reopened.setAllowsAllProjectFolders(true)
        try reopened.forgetAutomationGrants()
        #expect(!reopened.allowsAllProjectFolders && reopened.projectFolders.isEmpty)
        #expect(session.debugProjectScope(for: selected) == nil)
    }

    @Test func lockDuringAuthenticationCancelsTheRequestedChange() async throws {
        var closeSettings: () -> Void = {}
        let session = SecuritySettingsSession(storage: storage) { _ in closeSettings() }
        closeSettings = { [weak session] in session?.lock() }
        await #expect(throws: CancellationError.self) { try await session.setAllowsAllProjectFolders(true) }
        #expect(!session.isUnlocked)
        #expect(!session.allowsAllProjectFolders)
        #expect(try storage.savedAutomationGrants() == nil)
    }

    private func makeVM() throws -> VBVirtualMachine {
        let vm = try VBVirtualMachine(bundleURL: root.appendingPathComponent("Original.vbvm"), isNewInstall: true)
        try vm.saveMetadata()
        return vm
    }

    private func withLibrary(session: SecuritySettingsSession, _ body: (VMLibraryController, VBVirtualMachine) async throws -> Void) async throws {
        let suite = "AutomationAccessTests.\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let existing = try makeVM()
        let settings = VBSettingsContainer(with: try #require(UserDefaults(suiteName: suite)))
        settings.settings.libraryURL = root
        let library = VMLibraryController(settingsContainer: settings, security: session)
        try await body(library, existing)
    }

    @Test func batchCommitsOnceAndPreservesIndependentPermissions() async throws {
        var writes = 0
        var failWrite = false
        var controlled = storage
        controlled.saveAutomationGrants = { data in
            writes += 1
            if failWrite { throw Failure("Write failed") }
            try self.storage.saveAutomationGrants(data)
        }
        let session = SecuritySettingsSession(storage: controlled) { _ in }
        try await withLibrary(session: session) { library, original in
            let second = try VBVirtualMachine(creatingLinuxMachineAt: root.appending(path: "Linux.vbvm"))
            library.reload()
            let first = try AutomationIdentity(original)
            let other = try AutomationIdentity(second)
            try await session.unlock()
            try session.setMCPAccessEnabled(true)
            try session.setAllowsAnyMCPAgent(true)
            try await session.setDebugSetupEnabled(true)
            try session.changeDefaultAutomationAccess(.view, replacing: .off, review: .confirmed)
            try session.setAccess(.view, for: first)
            session.pauseAutomation(for: first)
            var notifications = 0
            let observer = session.observeChanges { notifications += 1 }
            defer { withExtendedLifetime(observer) {} }
            let batch = session.automationBatch(in: library)
            #expect(batch.skippedCount == 0)
            #expect(batch.increasesAccess(to: .view))
            #expect(!batch.increasesAccess(to: .view, for: first))
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.control, for: batch, in: library) }
            writes = 0
            try session.changeAutomationAccess(.control, for: batch, in: library, review: .dontShowAgain)
            #expect(writes == 1 && notifications == 1)
            #expect(session.permission(for: first) == .control && session.effectiveAccess(for: first) == .off)
            #expect(session.effectiveAccess(for: other) == .control)
            let all = session.automationBatch(in: library)
            failWrite = true
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.off, for: all, in: library) }
            #expect(session.isAutomationPaused(for: first))
            #expect(session.automationBatch(in: library) == all && notifications == 1)
            failWrite = false
            try session.setMCPAccessEnabled(false)
            try session.changeAutomationAccess(.view, for: all, in: library)
            #expect(session.permission(for: first) == .view && session.permission(for: other) == .view)
            let viewed = session.automationBatch(in: library)
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.control, for: viewed, in: library) }
            try session.changeAutomationAccess(.off, for: viewed, in: library)
            #expect(!session.isAutomationPaused(for: first))
            #expect(session.permission(for: first) == .off && session.permission(for: other) == .off)
            #expect(session.defaultAutomationAccess == .view && session.skipsAutomationConfirmation)
            #expect(session.allowsAnyMCPAgent && session.allowsDebugSetup)
        }
    }

    @Test func batchRechecksPermissionsAndMembershipAndSkipsConflicts() async throws {
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await withLibrary(session: session) { library, original in
            let batch = session.automationBatch(in: library)
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.control, for: batch, in: library, review: .confirmed) }
            try await session.unlock()
            try session.setCommandLineAccessEnabled(true)
            try session.setAccess(.view, for: AutomationIdentity(original))
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.control, for: batch, in: library, review: .confirmed) }
            let updated = session.automationBatch(in: library)
            let other = try VBVirtualMachine(creatingLinuxMachineAt: root.appending(path: "Linux.vbvm"))
            try FileManager.default.copyItem(at: original.bundleURL, to: root.appending(path: "Copy.vbvm"))
            library.reload()
            #expect(throws: Failure.self) { try session.changeAutomationAccess(.control, for: updated, in: library, review: .confirmed) }
            #expect(session.permission(for: other) == .off)
            let conflicted = session.automationBatch(in: library)
            #expect(conflicted.skippedCount == 2)
            try session.changeAutomationAccess(.control, for: conflicted, in: library, review: .confirmed)
            #expect(session.permission(for: other) == .control)
            #expect(session.permission(for: original) == .view)
        }
    }

    @Test func defaultsApplyAtCreationOnlyAndSurviveRelaunch() async throws {
        let owner = SecuritySettingsSession(storage: storage) { _ in }
        #expect(owner.defaultAutomationAccess == .off)
        #expect(throws: Failure.self) { try owner.changeDefaultAutomationAccess(.control, replacing: .off, review: .confirmed) }
        try await owner.unlock()
        #expect(throws: Failure.self) { try owner.changeDefaultAutomationAccess(.control, replacing: .off, review: .confirmed) }
        try owner.setCommandLineAccessEnabled(true)
        #expect(throws: Failure.self) { try owner.changeDefaultAutomationAccess(.control, replacing: .off) }
        try owner.changeDefaultAutomationAccess(.control, replacing: .off, review: .dontShowAgain)
        #expect(owner.hasGrants)
        let session = SecuritySettingsSession(storage: storage) { _ in }
        #expect(session.defaultAutomationAccess == .control && !session.isUnlocked)
        try await withLibrary(session: session) { library, original in
            #expect(session.permission(for: original) == .off)
            let linux = try VBVirtualMachine(creatingLinuxMachineAt: root.appending(path: "Linux.vbvm"))
            library.didCreateVirtualMachine(linux)
            #expect(session.permission(for: linux) == .control)
            let copy = try await library.duplicate(original)
            #expect(session.permission(for: copy) == .control)
            try await session.unlock()
            try session.changeDefaultAutomationAccess(.view, replacing: .control)
            #expect(session.permission(for: copy) == .control)
            #expect(throws: Failure.self) { try session.changeDefaultAutomationAccess(.control, replacing: .off) }
            try session.setAccess(.off, for: AutomationIdentity(copy))
            let fresh = try VBVirtualMachine(bundleURL: root.appending(path: "Fresh.vbvm"), isNewInstall: true)
            try fresh.saveMetadata()
            library.didCreateVirtualMachine(fresh)
            #expect(session.permission(for: fresh) == .view)
            try session.setCommandLineAccessEnabled(false)
            let disabled = try VBVirtualMachine(creatingLinuxMachineAt: root.appending(path: "Disabled.vbvm"))
            library.didCreateVirtualMachine(disabled)
            try session.setCommandLineAccessEnabled(true)
            library.reload()
            session.reload()
            #expect(session.permission(for: disabled) == .off)
            #expect(session.permission(for: copy) == .off)
            #expect(session.permission(for: original) == .off)
            try session.forgetAutomationGrants()
            #expect(session.defaultAutomationAccess == .off && !session.hasGrants)
            #expect(session.permission(for: fresh) == .off)
        }
    }

    @Test func grantsRequireUnlockAndPersistUntilRevoked() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = try makeVM()
        let identity = try AutomationIdentity(vm)
        let first = SecuritySettingsSession(storage: storage) { _ in }
        #expect(first.effectiveAccess(for: identity) == .off)
        #expect(throws: Failure.self) { try first.setAccess(.control, for: identity) }
        try await first.unlock()
        try first.setAccess(.view, for: identity)
        #expect(first.permission(for: vm).allows(.view))
        #expect(!first.permission(for: vm).allows(.control))
        try first.setAccess(.control, for: identity)
        first.lock()

        let second = SecuritySettingsSession(storage: storage) { _ in }
        #expect(second.permission(for: vm).allows(.view))
        #expect(second.permission(for: vm).allows(.control))
        #expect(throws: Failure.self) { try second.setAccess(.control, for: identity) }
        #expect(throws: Failure.self) { try second.forgetAutomationGrants() }
        try await second.unlock()
        try second.setAccess(.view, for: identity)
        #expect(first.effectiveAccess(for: identity) == .view)
        try second.setAccess(.off, for: identity)
        #expect(first.effectiveAccess(for: identity) == .off)
        #expect(!second.hasGrants)
    }

    @Test func toolbarPauseIsTemporaryAndPreservesTheApprovedLevel() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = try makeVM()
        let identity = try AutomationIdentity(vm)
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try session.setAccess(.control, for: identity)
        session.lock()
        let saved = try storage.savedAutomationGrants()
        var changes = [VMAccess]()
        let observer = session.observeChanges { changes.append(session.effectiveAccess(for: identity)) }
        defer { withExtendedLifetime(observer) {} }

        session.pauseAutomation(for: identity)
        session.reload()
        #expect(session.permission(for: vm) == .control)
        #expect(session.isAutomationPaused(for: identity))
        #expect(session.effectiveAccess(for: identity) == .off)
        #expect(try storage.savedAutomationGrants() == saved)
        let relaunched = SecuritySettingsSession(storage: storage) { _ in }
        #expect(relaunched.effectiveAccess(for: identity) == .control)

        try session.resumeAutomation(for: identity)
        #expect(!session.isUnlocked)
        #expect(!session.isAutomationPaused(for: identity))
        #expect(changes == [.off, .control])
        #expect(try storage.savedAutomationGrants() == saved)
    }

    @Test func resumeHonorsDowngradeAndRevocationWhilePaused() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try AutomationIdentity(makeVM())
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try session.setAccess(.control, for: identity)
        session.pauseAutomation(for: identity)
        try session.setAccess(.view, for: identity)
        #expect(session.effectiveAccess(for: identity) == .off)
        try session.resumeAutomation(for: identity)
        #expect(session.effectiveAccess(for: identity) == .view)
        session.pauseAutomation(for: identity)
        try session.setAccess(.off, for: identity)
        #expect(throws: Failure.self) { try session.resumeAutomation(for: identity) }
        #expect(session.effectiveAccess(for: identity) == .off)
        #expect(!session.hasGrants)
    }

    @Test func pauseCheckRequiresReadableSettingsAndStopsTheCurrentAction() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try AutomationIdentity(makeVM())
        let session = SecuritySettingsSession(storage: storage) { _ in }
        let check = session.automationPauseCheck(for: identity)
        try check()
        #expect(!session.hasGrants)
        try await session.unlock()
        try session.setAccess(.view, for: identity)
        try check()
        session.pauseAutomation(for: identity)
        let paused = session.automationPauseCheck(for: identity)
        try session.resumeAutomation(for: identity)
        #expect(throws: Failure.self) { try check() }
        #expect(throws: Failure.self) { try paused() }
        let resumed = session.automationPauseCheck(for: identity)
        try resumed()
        var grants = try storage.automationGrants()
        grants.machines[identity.uuid]?.suspended = true
        try storage.store(grants)
        #expect(throws: Failure.self) { try resumed() }
        try storage.saveAutomationGrants(Data("corrupt".utf8))
        #expect(throws: DecodingError.self) { try session.automationPauseCheck(for: identity)() }
    }

    @Test func previousToolbarSuspensionRequiresExplicitResumeForOriginalBundle() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = try makeVM()
        let identity = try AutomationIdentity(vm)
        var grants = AutomationGrants()
        grants.machines[identity.uuid] = .init(identity: identity, access: .view, suspended: true)
        try storage.store(grants)
        let session = SecuritySettingsSession(storage: storage) { _ in }
        #expect(session.permission(for: vm) == .view)
        #expect(session.isAutomationPaused(for: identity))
        #expect(session.effectiveAccess(for: identity) == .off)

        let copy = root.appendingPathComponent("Copy.vbvm")
        try FileManager.default.copyItem(at: vm.bundleURL, to: copy)
        let other = try AutomationIdentity(VBVirtualMachine(bundleURL: copy, isNewInstall: false))
        #expect(throws: Failure.self) { try session.resumeAutomation(for: other) }
        #expect(try storage.automationGrants() == grants)
        try session.resumeAutomation(for: identity)
        #expect(!session.isUnlocked)
        #expect(session.effectiveAccess(for: identity) == .view)
        #expect(session.effectiveAccess(for: other) == .off)
        #expect(try storage.automationGrants().grant(for: identity)?.suspended == false)
    }

    @Test func requestHistoryIsBoundedInMemoryAndClearedOnRevoke() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try AutomationIdentity(makeVM())
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try session.setAccess(.view, for: identity)
        let saved = try storage.savedAutomationGrants()
        for _ in 0..<55 {
            session.recordAutomationRequest(.status, from: .mcp(clientName: String(repeating: "a", count: 100)), for: identity)
        }
        session.recordAutomationRequest(.screenshot, from: .mcp(clientName: " \nAgent\u{202e} "), for: identity)
        var history = session.recentAutomationRequests(for: identity)
        #expect(history.count == 50)
        #expect(history.first?.operation == .screenshot)
        #expect(history.first?.source == .mcp(clientName: "Agent"))
        #expect(history.last?.source == .mcp(clientName: String(repeating: "a", count: 64)))

        // Requests that only observe the virtual machine can't push out the ones that changed it.
        session.recordAutomationRequest(.type, from: .commandLine, for: identity)
        for _ in 0..<200 { session.recordAutomationRequest(.status, from: .mcp(clientName: nil), for: identity) }
        history = session.recentAutomationRequests(for: identity)
        #expect(history.count == 51)
        #expect(history.last?.operation == .type)
        for _ in 0..<55 { session.recordAutomationRequest(.click, from: .commandLine, for: identity) }
        history = session.recentAutomationRequests(for: identity)
        #expect(history.count == 100)
        #expect(!history.contains { $0.operation == .type })
        #expect(history.first?.operation == .click)
        #expect(try storage.savedAutomationGrants() == saved)
        try session.setAccess(.off, for: identity)
        #expect(session.recentAutomationRequests(for: identity).isEmpty)
    }

    @Test func grantFollowsRenameButDoesNotTransferToAnotherBundleOrIdentifier() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try makeVM()
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try session.setAccess(.control, for: AutomationIdentity(original))
        let destination = root.appendingPathComponent("Renamed.vbvm")
        try FileManager.default.moveItem(at: original.bundleURL, to: destination)
        var renamed = try VBVirtualMachine(bundleURL: destination, isNewInstall: false)
        #expect(session.permission(for: renamed) == .control)
        try FileManager.default.copyItem(at: destination, to: original.bundleURL)
        #expect(session.permission(for: original) == .off)
        renamed.uuid = UUID()
        #expect(session.permission(for: renamed) == .off)
        try session.forgetAutomationGrants()
        #expect(!session.hasGrants)
    }

    @Test func unreadableOrUnsupportedRecordsDenyAccess() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try AutomationIdentity(makeVM())
        let session = SecuritySettingsSession(storage: storage) { _ in }
        try await session.unlock()
        try session.setAccess(.control, for: identity)
        var future = try storage.automationGrants()
        future.version += 1
        try storage.store(future)
        #expect(session.effectiveAccess(for: identity) == .off)
        try storage.saveAutomationGrants(Data("corrupt".utf8))
        session.reload()
        #expect(!session.canReadGrants)
        #expect(session.effectiveAccess(for: identity) == .off)
        try session.forgetAutomationGrants()
        #expect(session.canReadGrants)
        #expect(!session.hasGrants)
    }
}
