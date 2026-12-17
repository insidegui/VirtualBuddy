import Foundation
import Testing
@testable import VirtualCore

@MainActor
struct AutomationAccessTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let storage = SecuritySettingsStorage.inMemory()

    private func makeVM() throws -> VBVirtualMachine {
        let vm = try VBVirtualMachine(bundleURL: root.appendingPathComponent("Original.vbvm"), isNewInstall: true)
        try vm.saveMetadata()
        return vm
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
        try second.suspendAutomation(for: vm.uuid)
        #expect(first.effectiveAccess(for: identity) == .off)
        #expect(second.isSuspended(vm.uuid))
        #expect(throws: Failure.self) { try second.setAccess(.control, for: identity) }
        #expect(throws: Failure.self) { try second.forgetAutomationGrants() }
        try await second.unlock()
        try second.setAccess(.view, for: identity)
        #expect(!second.isSuspended(vm.uuid))
        #expect(first.effectiveAccess(for: identity) == .view)
        try second.setAccess(.off, for: identity)
        #expect(first.effectiveAccess(for: identity) == .off)
        #expect(!second.hasGrants)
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
