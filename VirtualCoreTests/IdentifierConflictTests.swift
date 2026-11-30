import Foundation
import Testing
import VirtualWormhole
@testable import VirtualCore

/// Stands in for the host's Keychain, which a test bundle can't use.
private final class HostApprovals: @unchecked Sendable {
    private var digests: [String: Data] = [:]
    var store: SettingApprovals {
        SettingApprovals(digest: { self.digests[$0] }, record: { self.digests[$1] = $0 })
    }
}

@MainActor
struct IdentifierConflictTests {
    private let rootURL: URL
    private let libraryURL: URL
    private let suiteName = "IdentifierConflictTests.\(UUID().uuidString)"
    private let host = HostApprovals()
    private let rules = [ServiceTunnel(listensOnHost: false, listener: .tcp(8000), destination: .unix("/private/tmp/example.sock"))]

    init() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("IdentifierConflictTests-\(UUID().uuidString)", isDirectory: true)
        libraryURL = rootURL.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
    }

    private func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }

    private func makeLibrary() throws -> VMLibraryController {
        let container = VBSettingsContainer(with: try #require(UserDefaults(suiteName: suiteName)))
        container.settings.libraryURL = libraryURL
        return VMLibraryController(settingsContainer: container)
    }

    private func makeVM(named name: String) throws -> VBVirtualMachine {
        let vm = try VBVirtualMachine(bundleURL: libraryURL.appendingPathComponent("\(name).vbvm"), isNewInstall: true)
        try vm.saveMetadata()
        return vm
    }

    /// Copies the bundle the way Finder would, which keeps the identifier.
    private func copyOutsideOfVirtualBuddy(_ vm: VBVirtualMachine, to url: URL) throws -> VBVirtualMachine {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: vm.bundleURL, to: url)
        return try VBVirtualMachine(bundleURL: url, isNewInstall: false, createIfNeeded: false)
    }

    private func loaded(_ name: String, in library: VMLibraryController) throws -> VBVirtualMachine {
        try #require(library.virtualMachine(named: name))
    }

    private var setting: ApprovedVMSetting<[ServiceTunnel]> { VBVirtualMachine.tunnelSetting(approvals: host.store) }

    private func assignNewIdentifier(to vm: VBVirtualMachine, in library: VMLibraryController) throws -> VBVirtualMachine {
        let host = host
        return try library.assignNewIdentifier(to: vm) { current, updated in
            try VBVirtualMachine.tunnelSetting(approvals: host.store).carryApproval(from: current, to: updated)
        }
    }

    @Test func virtualMachinesWithTheirOwnIdentifiersHaveNoConflict() throws {
        defer { cleanUp() }
        _ = try makeVM(named: "First")
        _ = try makeVM(named: "Second")
        let library = try makeLibrary()

        #expect(library.conflictingMachineIdentifiers.isEmpty)
        #expect(!library.hasIdentifierConflict(try loaded("First", in: library)))
        #expect(library.identifierConflicts(for: try loaded("First", in: library)).isEmpty)
    }

    @Test func bundleCopiedOutsideOfVirtualBuddyConflictsWithItsOriginal() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        _ = try copyOutsideOfVirtualBuddy(original, to: libraryURL.appendingPathComponent("Copy.vbvm"))
        _ = try makeVM(named: "Unrelated")
        let library = try makeLibrary()

        #expect(library.conflictingMachineIdentifiers == [original.uuid])
        #expect(library.hasIdentifierConflict(try loaded("Original", in: library)))
        #expect(library.hasIdentifierConflict(try loaded("Copy", in: library)))
        #expect(!library.hasIdentifierConflict(try loaded("Unrelated", in: library)))
        #expect(library.identifierConflicts(for: try loaded("Original", in: library)).map(\.name) == ["Copy"])
        #expect(library.identifierConflicts(for: try loaded("Copy", in: library)).map(\.name) == ["Original"])
    }

    @Test func copyThatIsNotInTheLibraryConflictsWithTheOneThatIs() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        let copy = try copyOutsideOfVirtualBuddy(original, to: rootURL.appendingPathComponent("External/Original.vbvm"))
        let library = try makeLibrary()

        #expect(library.conflictingMachineIdentifiers.isEmpty)
        #expect(library.identifierConflicts(for: copy).map(\.bundleURL.lastPathComponent) == ["Original.vbvm"])
    }

    @Test func newIdentifierResolvesTheConflictAndLeavesTheOtherVirtualMachineAlone() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        _ = try copyOutsideOfVirtualBuddy(original, to: libraryURL.appendingPathComponent("Copy.vbvm"))
        let library = try makeLibrary()

        let updated = try assignNewIdentifier(to: try loaded("Copy", in: library), in: library)

        #expect(updated.uuid != original.uuid)
        #expect(library.conflictingMachineIdentifiers.isEmpty)
        #expect(try loaded("Copy", in: library).uuid == updated.uuid)
        #expect(try loaded("Original", in: library).uuid == original.uuid)

        /// The new identifier is what's found on the next launch as well.
        #expect(try VBVirtualMachine(bundleURL: updated.bundleURL, isNewInstall: false, createIfNeeded: false).uuid == updated.uuid)
    }

    @Test func copyOpenedFromOutsideTheLibraryCanBeAddedOnceItHasItsOwnIdentifier() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        let copy = try copyOutsideOfVirtualBuddy(original, to: rootURL.appendingPathComponent("External/Original.vbvm"))
        let library = try makeLibrary()

        let updated = try assignNewIdentifier(to: copy, in: library)
        let added = try #require(library.addExternalVirtualMachine(at: updated.bundleURL))

        #expect(added.uuid == updated.uuid)
        #expect(library.virtualMachines.count == 2)
        #expect(library.conflictingMachineIdentifiers.isEmpty)
    }

    @Test func virtualMachineKeepsItsApprovedSettingsWithItsNewIdentifier() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        try setting.approve(rules, in: original)
        let library = try makeLibrary()

        let updated = try assignNewIdentifier(to: try loaded("Original", in: library), in: library)

        #expect(updated.uuid != original.uuid)
        #expect(setting.read(from: updated) == .approved(rules))
    }

    @Test func copyMadeOutsideOfVirtualBuddyGainsNoApprovalFromItsNewIdentifier() throws {
        defer { cleanUp() }
        let original = try makeVM(named: "Original")
        try setting.approve(rules, in: original)
        _ = try copyOutsideOfVirtualBuddy(original, to: libraryURL.appendingPathComponent("Copy.vbvm"))
        let library = try makeLibrary()

        let updated = try assignNewIdentifier(to: try loaded("Copy", in: library), in: library)

        #expect(setting.read(from: updated) == .needsApproval(rules))
        #expect(try setting.approvedValue(in: updated) == nil)
        #expect(setting.read(from: try loaded("Original", in: library)) == .approved(rules))
    }
}
