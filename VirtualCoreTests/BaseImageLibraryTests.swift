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
        return VMLibraryController(settingsContainer: container, security: security)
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
