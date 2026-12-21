import Foundation
import Testing
@testable import VirtualCore

/// Base images as the app works with them: through the library, which is what the UI and the command-line tool call.
@MainActor
struct BaseImageLibraryTests {
    private let fixture: BaseImageFixture
    private let suiteName = "BaseImageLibraryTests.\(UUID().uuidString)"

    init() throws {
        fixture = try BaseImageFixture()
    }

    private func cleanUp() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        fixture.cleanUp()
    }

    private func makeLibrary(security: SecuritySettingsSession? = nil) throws -> VMLibraryController {
        let container = VBSettingsContainer(with: try #require(UserDefaults(suiteName: suiteName)))
        container.settings.libraryURL = fixture.libraryURL
        return VMLibraryController(settingsContainer: container, security: security, reservationRoot: fixture.rootURL)
    }

    private func loaded(_ name: String, in library: VMLibraryController) throws -> VBVirtualMachine {
        try #require(library.virtualMachine(named: name))
    }

    private func error<T>(from work: () async throws -> T) async -> BaseImageError? {
        do {
            _ = try await work()
            return nil
        } catch {
            return error as? BaseImageError
        }
    }

    @Test func savedSessionRequiresExplicitSelectionAndBlocksTrash() async throws {
        defer { cleanUp() }
        let vm = try fixture.makeVirtualMachine()
        try fixture.saveSession(in: vm, diskName: "Disk.img")
        let library = try makeLibrary()
        let claims = library.reservations
        #expect(throws: VMReservationError.self) {
            try claims.reserve([vm], allowSaved: false, ttl: 60, request: UUID())
        }
        let explicit = try claims.reserve([vm], allowSaved: true, ttl: 60, request: UUID())
        await #expect(throws: VMReservationError.self) {
            try await claims.release(explicit.reservationID, keep: false, trash: vm.uuid)
        }
        #expect(try claims.target(of: explicit.reservationID).savedSession != nil)
        try await claims.release(explicit.reservationID, keep: false, trash: nil)
        #expect(try loaded(vm.name, in: library).savedSession != nil)
    }

    @Test func orderedReservationsExcludeAliasesAndSurviveRelaunch() async throws {
        defer { cleanUp() }
        let first = try fixture.makeVirtualMachine(named: "First")
        let second = try fixture.makeVirtualMachine(named: "Second")
        let library = try makeLibrary()
        let other = try makeLibrary()
        let a = try library.reservations.reserve([first], allowSaved: true, ttl: 90, request: UUID())
        let b = try other.reservations.reserve([first, first, second], allowSaved: false, ttl: 90, request: UUID())
        #expect(a.vmUUID == first.uuid && b.vmUUID == second.uuid)
        #expect(throws: VMReservationError.self) {
            try library.reservations.reserve([second, first], allowSaved: false, ttl: 90, request: UUID())
        }
        #expect(throws: VMReservationError.self) { try library.rename(second, to: "Wrong") }
        #expect(throws: VMReservationError.self) { try library.reservations.requireAccess(to: first) }
        #expect(try other.reservations.renew(a.reservationID).vmUUID == first.uuid)
        try await other.reservations.takeOver(first)
        #expect(throws: VMReservationError.self) { try library.reservations.renew(a.reservationID) }
        try await library.reservations.release(b.reservationID, keep: false, trash: nil)
        #expect(try fixture.visibleEntries() == ["First.vbvm", "Second.vbvm"])
    }

    @Test func unreadableJournalProtectsClaimsUntilRepaired() throws {
        defer { cleanUp() }
        let vm = try fixture.makeVirtualMachine()
        let library = try makeLibrary()
        let store = VMReservationStore(libraryURL: library.libraryURL, root: fixture.rootURL)
        let file = store.directory.appendingPathComponent("Claims.plist")
        let first = try library.reservations.reserve([vm], allowSaved: true, ttl: 60, request: UUID())
        let original = try Data(contentsOf: file)
        let damaged = Data("damaged".utf8)
        let incompatible = try PropertyListEncoder().encode(["futureVersion": 1])

        for data in [damaged, incompatible] {
            try data.write(to: file, options: .atomic)
            #expect(library.reservations.isReserved(vm))
            #expect(throws: VMReservationError.self) { try library.reservations.requireAccess(to: vm) }
            #expect(throws: VMReservationError.self) {
                try library.reservations.reserve([vm], allowSaved: true, ttl: 60, request: UUID())
            }
            #expect(try Data(contentsOf: file) == data)
        }

        try original.write(to: file, options: .atomic)
        #expect(try library.reservations.renew(first.reservationID).vmUUID == vm.uuid)
    }

    @Test func missingJournalAfterInterruptedRecoveryPreservesBackup() throws {
        defer { cleanUp() }
        let store = VMReservationStore(libraryURL: fixture.libraryURL, root: fixture.rootURL)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let file = store.directory.appendingPathComponent("Claims.plist")
        let backup = store.directory.appendingPathComponent("Claims.unreadable.plist")
        let damaged = Data("damaged".utf8)
        try damaged.write(to: file)
        #expect(throws: VMReservationError.self) { try store.read() }

        // An older build moved the journal aside but never wrote its replacement.
        try FileManager.default.moveItem(at: file, to: backup)
        let request = UUID()
        try store.update { $0.finished[request] = Date() }
        try store.update { $0.finished[UUID()] = Date() }
        #expect(try store.read().finished[request] != nil)
        #expect(try Data(contentsOf: backup) == damaged)
    }

    @Test func monotonicExpiryAndHandoffDrainOutstandingWork() async throws {
        defer { cleanUp() }
        let vm = try fixture.makeVirtualMachine()
        let library = try makeLibrary()
        var instant = ContinuousClock.now
        let coordinator = VMReservationCoordinator(library: library, root: fixture.rootURL, now: { instant })
        let receipt = try coordinator.reserve([vm], allowSaved: true, ttl: 30, request: UUID())
        instant += .seconds(20)
        _ = try coordinator.renew(receipt.reservationID)
        instant += .seconds(20)
        await coordinator.expire()
        #expect(coordinator.isReserved(vm))
        instant += .seconds(11)
        await coordinator.expire()
        #expect(!coordinator.isReserved(vm))
        #expect(throws: VMReservationError.self) { try coordinator.target(of: receipt.reservationID) }

        let next = try coordinator.reserve([vm], allowSaved: true, ttl: 60, request: UUID())
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let wait = Task {
            defer { signal.finish() }
            try await coordinator.withOperation(on: vm, reservation: next.reservationID) {
                signal.yield()
                try await Task.sleep(for: .seconds(30))
            }
        }
        var iterator = entered.makeAsyncIterator()
        guard await iterator.next() != nil else {
            try await wait.value
            Issue.record("The wait never began")
            return
        }
        try await coordinator.takeOver(vm)
        if case .success = await wait.result { Issue.record("Wait continued past takeover") }
        #expect(!coordinator.isReserved(vm))
    }

    @Test(arguments: [true, false], [true, false])
    func resetCancelsCommandsAccordingToOwnership(owned: Bool, ignoresCancellation: Bool) async throws {
        defer { cleanUp() }
        let vm = try fixture.makeVirtualMachine()
        let library = try makeLibrary()
        let coordinator = library.reservations
        let id = owned ? try coordinator.reserve([vm], allowSaved: true, ttl: 60, request: UUID()).reservationID : nil
        let (entered, signal) = AsyncStream.makeStream(of: Void.self)
        let wait = Task {
            defer { signal.finish() }
            try await coordinator.withOperation(on: vm, reservation: id) {
                signal.yield()
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError where ignoresCancellation { }
            }
        }
        var iterator = entered.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        try await coordinator.withOperation(on: vm, reservation: id, reset: true) { }
        do {
            try await wait.value
            Issue.record("The cancelled command returned a result")
        } catch VMReservationError.lost {
            #expect(owned)
        } catch VMReservationError.busy {
            #expect(!owned)
        }
    }

    @Test @available(macOS 27.0, *)
    func explicitExpiryChecksRespectCleanupBackoff() async throws {
        defer { cleanUp() }
        let base = try fixture.makeBaseImage()
        let library = try makeLibrary()
        let claim = try await library.reservations.create(from: base, ttl: 60, request: UUID())
        let vm = try library.reservations.target(of: claim.reservationID)
        var instant = ContinuousClock.now
        let coordinator = VMReservationCoordinator(library: library, root: fixture.rootURL, now: { instant })
        var attempts = 0
        coordinator.closeSession = { _ in
            attempts += 1
            throw VMReservationError.busy
        }

        instant += .seconds(61)
        await coordinator.expire()
        await coordinator.expire()
        #expect(attempts == 1)
        instant += .seconds(1)
        await coordinator.expire()
        #expect(attempts == 2)
        instant += .seconds(1)
        await coordinator.expire()
        #expect(attempts == 2)
        instant += .seconds(1)
        await coordinator.expire()
        #expect(attempts == 3)
        try await coordinator.takeOver(vm)
    }

    @Test @available(macOS 27.0, *)
    func queuedResetYieldsToDuplicationWaitingForTheSameController() async throws {
        defer { cleanUp() }
        let base = try fixture.makeBaseImage()
        let library = try makeLibrary()
        let vm = try await library.createVirtualMachine(from: base, named: "Runner")
        let controller = VMController(with: vm, library: library)
        let overlay = vm.bundleURL.appendingPathComponent("Disk.asif")
        let contents = Data("changes".utf8)
        try contents.write(to: overlay)

        // Run each task up to its first suspension so both queue behind the same lease in order.
        let (reset, duplicate) = await controller.performExclusively {
            let reset = Task.immediate { try await library.resetToBaseImage(vm) }
            #expect(!library.isBeingDuplicated(vm))
            let duplicate = Task.immediate { try await library.duplicate(vm) }
            #expect(library.isBeingDuplicated(vm))
            return (reset, duplicate)
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            Issue.record("Reset and duplication are waiting on each other")
            reset.cancel()
        }
        defer { timeout.cancel() }
        await #expect(throws: Failure.self) { try await reset.value }
        let copy = try await duplicate.value
        #expect(try Data(contentsOf: overlay) == contents)
        #expect(try Data(contentsOf: copy.bundleURL.appendingPathComponent("Disk.asif")) == contents)
        #expect(!library.isBeingDuplicated(vm))
        #expect(!controller.hasPendingOperation)
    }

    @Test @available(macOS 27.0, *)
    func freshClaimsPublishOnceAndKeepTheirIdentityThroughReset() async throws {
        defer { cleanUp() }
        let base = try fixture.makeBaseImage()
        let library = try makeLibrary()
        let request = UUID()
        async let a = library.reservations.create(from: base, ttl: 60, request: request)
        async let b = library.reservations.create(from: base, ttl: 60, request: UUID())
        let (first, second) = try await (a, b)
        #expect(first.created && second.created && first.vmUUID != second.vmUUID)
        #expect(try await library.reservations.create(from: base, ttl: 60, request: request) == first)
        let vm = try library.reservations.target(of: first.reservationID)
        let sibling = try library.reservations.target(of: second.reservationID)
        #expect(try Data(contentsOf: vm.machineIdentifierURL) != Data(contentsOf: sibling.machineIdentifierURL))
        let disk = vm.bundleURL.appendingPathComponent("Disk.asif")
        try Data("changed".utf8).write(to: disk)
        await #expect(throws: VMReservationError.self) { try await library.resetToBaseImage(vm) }
        await #expect(throws: VMReservationError.self) {
            try await library.reservations.release(first.reservationID, keep: false, trash: sibling.uuid)
        }
        #expect(FileManager.default.fileExists(atPath: disk.path))
        try await library.reservations.withOperation(on: vm, reservation: first.reservationID, reset: true) {
            try await library.resetToBaseImage(vm)
        }
        #expect(!FileManager.default.fileExists(atPath: disk.path))
        #expect(try library.reservations.target(of: first.reservationID).uuid == vm.uuid)
        try await library.reservations.release(first.reservationID, keep: true, trash: nil)
        await #expect(throws: VMReservationError.self) {
            try await library.reservations.create(from: base, ttl: 60, request: request)
        }
        try await library.reservations.takeOver(sibling)
        #expect(library.virtualMachines(linkedTo: base).count == 2)
    }

    @Test @available(macOS 27.0, *)
    func replacementCannotInheritAutomaticDisposal() async throws {
        defer { cleanUp() }
        let base = try fixture.makeBaseImage()
        let library = try makeLibrary()
        let claim = try await library.reservations.create(from: base, ttl: 60, request: UUID())
        let vm = try library.reservations.target(of: claim.reservationID)
        let original = fixture.rootURL.appendingPathComponent("Moved.vbvm")
        try FileManager.default.moveItem(at: vm.bundleURL, to: original)
        try FileManager.default.copyItem(at: original, to: vm.bundleURL)
        library.reload(animated: false)
        await #expect(throws: VMReservationError.self) {
            try await library.reservations.release(claim.reservationID, keep: false, trash: nil)
        }
        #expect(FileManager.default.fileExists(atPath: vm.bundleURL.path))
        try await library.reservations.takeOver(vm)
    }

    @Test func baseImagesInTheLibraryAreNotMistakenForVirtualMachines() throws {
        defer { cleanUp() }
        let baseImage = try fixture.makeBaseImage(named: "Clean")
        let library = try makeLibrary()

        #expect(library.baseImages.map(\.id) == [baseImage.id])
        #expect(library.virtualMachines.map(\.name) == ["Source of Clean"])
    }

    @Test @available(macOS 27.0, *)
    func baseImageCreatedFromVirtualMachineShowsUpNextToIt() async throws {
        defer { cleanUp() }
        _ = try fixture.makeVirtualMachine(named: "Original")
        let library = try makeLibrary()
        let original = try loaded("Original", in: library)

        #expect(library.baseImageCreationIssue(for: original) == nil)

        let baseImage = try await library.createBaseImage(from: original, named: "  Clean ")

        #expect(baseImage.name == "Clean")
        #expect(library.baseImages.map(\.id) == [baseImage.id])
        #expect(library.virtualMachines.map(\.name) == ["Original"])
        #expect(library.virtualMachines(linkedTo: baseImage).isEmpty)

        /// The virtual machine is only unavailable while the base image is being created.
        #expect(library.duplicatingMachineIdentifiers.isEmpty)
        #expect(library.baseImageSourceMachineIdentifiers.isEmpty)
        #expect(library.baseImage(for: original) == nil)
    }

    @Test @available(macOS 27.0, *)
    func namesThatCanNotBeUsedAreRefusedBeforeAnythingIsCreated() async throws {
        defer { cleanUp() }
        _ = try fixture.makeBaseImage(named: "Clean")
        let library = try makeLibrary()
        let source = try loaded("Source of Clean", in: library)

        #expect(await error { try await library.createBaseImage(from: source, named: "Clean") } == .nameInUse("Clean"))
        #expect(throws: (any Error).self) { try library.urlForNewBaseImage(named: "ab") }
        #expect(throws: (any Error).self) { try library.urlForNewBaseImage(named: "Clean/Copy") }
        #expect(throws: (any Error).self) { try library.urlForNewBaseImage(named: ".hidden") }
        #expect(throws: VBVirtualMachine.BundleAlreadyExistsError.self) { try library.urlForNewVirtualMachine(named: "Source of Clean") }

        #expect(try fixture.visibleEntries() == ["Clean.vbbase", "Source of Clean.vbvm"])
        #expect(library.duplicatingMachineIdentifiers.isEmpty)
    }

    @Test @available(macOS 27.0, *)
    func virtualMachineCreatedFromBaseImageIsLinkedToItAndBroughtIntoView() async throws {
        defer { cleanUp() }
        let baseImage = try fixture.makeBaseImage(named: "Clean")
        let library = try makeLibrary()

        let runner = try await library.createVirtualMachine(from: baseImage, named: "Runner")
        let other = try await library.createVirtualMachine(from: baseImage, named: "Other Runner")

        #expect(Set(library.virtualMachines.map(\.name)) == ["Source of Clean", "Runner", "Other Runner"])
        #expect(Set(library.virtualMachines(linkedTo: baseImage).map(\.name)) == ["Runner", "Other Runner"])
        #expect(library.baseImage(for: try loaded("Runner", in: library))?.id == baseImage.id)
        #expect(library.recentlyDuplicatedMachineIdentifier == other.id)

        /// Neither is a copy of the other as far as the library is concerned.
        #expect(runner.uuid != other.uuid)
        #expect(library.conflictingMachineIdentifiers.isEmpty)

        /// A virtual machine that depends on a base image can't become one itself, since a base image has to stand on its own.
        let issue = try #require(library.baseImageCreationIssue(for: try loaded("Runner", in: library)))
        #expect(await error { try await library.createBaseImage(from: runner, named: "Second Generation") } == .notEligible(issue))
        #expect(library.baseImages.map(\.id) == [baseImage.id])
    }

    @Test @available(macOS 27.0, *)
    func defaultAutomationAccessAppliesToCreationButNotReset() async throws {
        defer { cleanUp() }
        let baseImage = try fixture.makeBaseImage(named: "Clean")
        let session = SecuritySettingsSession(storage: .inMemory()) { _ in }
        let library = try makeLibrary(security: session)
        try await session.unlock()
        try session.setMCPAccessEnabled(true)
        try session.changeDefaultAutomationAccess(.control, replacing: .off, review: .confirmed)
        session.lock()
        let runner = try await library.createVirtualMachine(from: baseImage, named: "Runner")
        #expect(session.permission(for: runner) == .control)
        #expect(try session.permission(for: loaded("Source of Clean", in: library)) == .off)

        try await session.unlock()
        try session.setAccess(.off, for: AutomationIdentity(runner))
        try await library.resetToBaseImage(runner)
        #expect(try session.permission(for: loaded("Runner", in: library)) == .off)
    }

    @Test @available(macOS 27.0, *)
    func baseImageThatVirtualMachinesDependOnCanNotBeRemoved() async throws {
        defer { cleanUp() }
        let baseImage = try fixture.makeBaseImage(named: "Clean")
        let library = try makeLibrary()
        _ = try await library.createVirtualMachine(from: baseImage, named: "Runner")

        #expect(await error { try await library.moveToTrash(baseImage) } == .inUse(name: "Clean", virtualMachines: ["Runner"]))
        #expect(FileManager.default.fileExists(atPath: baseImage.bundleURL.path))
        #expect(library.baseImages.map(\.id) == [baseImage.id])
    }

    @Test @available(macOS 27.0, *)
    func resetThroughTheLibraryDiscardsWhatTheVirtualMachineChanged() async throws {
        defer { cleanUp() }
        let baseImage = try fixture.makeBaseImage(named: "Clean")
        let library = try makeLibrary()
        let runner = try await library.createVirtualMachine(from: baseImage, named: "Runner")

        let overlayURL = runner.diskImageURL(for: try runner.bootDevice)
        try Data("what the virtual machine wrote".utf8).write(to: overlayURL)
        try Data("what the virtual machine changed".utf8).write(to: runner.auxiliaryStorageURL)

        try await library.resetToBaseImage(try loaded("Runner", in: library))

        #expect(!FileManager.default.fileExists(atPath: overlayURL.path))
        #expect(try Data(contentsOf: runner.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage)
        #expect(library.baseImage(for: try loaded("Runner", in: library))?.id == baseImage.id)

        /// There's nothing to go back to for a virtual machine that has a disk of its own.
        let source = try loaded("Source of Clean", in: library)
        #expect(await error { try await library.resetToBaseImage(source) } == .notLinked("Source of Clean"))
        #expect(try Data(contentsOf: source.bundleURL.appendingPathComponent("Disk.img")) == BaseImageFixture.diskContents)
    }
}
