import Foundation
import Testing
@testable import VirtualCore

/// A stand-in for a virtual machine's library, with files in place of real disks so that nothing has to be virtualized.
struct BaseImageFixture {
    let rootURL: URL
    let libraryURL: URL

    static let diskContents = Data("the operating system".utf8)
    static let auxiliaryStorage = Data("boot configuration for the base".utf8)
    static let hardwareModel = Data("hardware model".utf8)

    init() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("BaseImageTests-\(UUID().uuidString)", isDirectory: true)
        libraryURL = rootURL.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: rootURL)
    }

    var store: VBBaseImageStore { VBBaseImageStore(libraryURL: libraryURL) }

    func vmURL(_ name: String) -> URL {
        libraryURL.appendingPathComponent("\(name).\(VBVirtualMachine.bundleExtension)", isDirectory: true)
    }

    func baseURL(_ name: String) -> URL {
        libraryURL.appendingPathComponent("\(name).\(VBBaseImage.bundleExtension)", isDirectory: true)
    }

    /// A macOS virtual machine that finished installing, with a raw boot disk.
    func makeVirtualMachine(named name: String = "Original", configure: (inout VBVirtualMachine) -> Void = { _ in }) throws -> VBVirtualMachine {
        var model = try VBVirtualMachine(bundleURL: vmURL(name), isNewInstall: true)
        model.metadata.installFinished = true
        model.configuration.hardware.storageDevices = [
            VBStorageDevice(
                isBootVolume: true,
                isReadOnly: false,
                isUSBMassStorageDevice: false,
                backing: .managedImage(VBManagedDiskImage(id: "__BOOT__", filename: "Disk", size: UInt64(Self.diskContents.count), format: .raw))
            ),
            VBStorageDevice(
                isBootVolume: false,
                isReadOnly: false,
                isUSBMassStorageDevice: false,
                backing: .managedImage(VBManagedDiskImage(filename: "Extra", size: 1024, format: .raw))
            )
        ]
        configure(&model)
        try model.saveMetadata()

        try Self.diskContents.write(to: model.bundleURL.appendingPathComponent("Disk.img"))
        try Self.auxiliaryStorage.write(to: model.auxiliaryStorageURL)
        try Self.hardwareModel.write(to: model.hardwareModelURL)
        try Data("machine identifier".utf8).write(to: model.machineIdentifierURL)

        return try VBVirtualMachine(bundleURL: model.bundleURL, isNewInstall: false, createIfNeeded: false)
    }

    func makeBaseImage(named name: String = "Base") throws -> VBBaseImage {
        let source = try makeVirtualMachine(named: "Source of \(name)")
        return try BaseImageCreator().createBaseImage(from: source, at: baseURL(name))
    }

    func provisioner(fileSystem: SavedSessionFileSystem = DefaultSavedSessionFileSystem()) -> LinkedVMProvisioner {
        LinkedVMProvisioner(fileSystem: fileSystem, makeMachineIdentifier: { Data(UUID().uuidString.utf8) })
    }

    func visibleEntries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: libraryURL.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    func removeHiddenEntries() throws {
        for entry in try FileManager.default.contentsOfDirectory(atPath: libraryURL.path) where entry.hasPrefix(".") {
            try FileManager.default.removeItem(at: libraryURL.appendingPathComponent(entry))
        }
    }

    func saveSession(in model: VBVirtualMachine, diskName: String) throws {
        let storage = SavedSessionStorage(bundleURL: model.bundleURL, hostECID: ProcessInfo.processInfo.machineECID)

        let plan = SavedSessionCapturePlan(
            resources: [
                .init(id: "disk", role: .disk, sourceURL: model.bundleURL.appendingPathComponent(diskName), workingPath: diskName),
                .init(id: "aux", role: .auxiliaryStorage, sourceURL: model.auxiliaryStorageURL, workingPath: "AuxiliaryStorage"),
                .init(id: "mid", role: .machineIdentifier, sourceURL: model.machineIdentifierURL, workingPath: "MachineIdentifier"),
                .init(id: "hw", role: .hardwareModel, sourceURL: model.hardwareModelURL, workingPath: "HardwareModel")
            ],
            configuration: model.configuration,
            runtimeDescription: .init(configuration: .init()),
            screenshotSourceURL: nil,
            wasPausedBeforeSave: false,
            memorySize: 1
        )

        let staged = try storage.stageCapture(plan)
        try Data("state".utf8).write(to: staged.stateFileURL)
        try storage.publish(staged)
    }
}

// MARK: - Creating a Base Image

struct BaseImageCreationTests {
    private let fixture: BaseImageFixture

    init() throws {
        fixture = try BaseImageFixture()
    }

    @Test func baseImageHasEverythingAVirtualMachineNeedsToStartFromIt() throws {
        defer { fixture.cleanUp() }

        let source = try fixture.makeVirtualMachine()
        let baseImage = try BaseImageCreator().createBaseImage(from: source, at: fixture.baseURL("Sequoia"))

        #expect(baseImage.name == "Sequoia")
        #expect(baseImage.metadata.sourceName == "Original")
        #expect(baseImage.metadata.systemType == .mac)
        #expect(baseImage.metadata.disk == VBBaseImage.Disk(fileName: "Disk.img", format: .raw, size: UInt64(BaseImageFixture.diskContents.count)))

        #expect(try Data(contentsOf: baseImage.diskImageURL) == BaseImageFixture.diskContents)
        #expect(try Data(contentsOf: baseImage.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage)
        #expect(try Data(contentsOf: baseImage.hardwareModelURL) == BaseImageFixture.hardwareModel)

        try baseImage.verifyDiskImage()
        #expect(fixture.store.baseImages().map(\.id) == [baseImage.id])
    }

    @Test func diskOfBaseImageCanNotBeWrittenTo() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()

        let permissions = try #require(FileManager.default.attributesOfItem(atPath: baseImage.diskImageURL.path)[.posixPermissions] as? NSNumber)
        #expect(permissions.intValue & 0o222 == 0)
    }

    @Test func virtualMachineIsLeftAsItWas() throws {
        defer { fixture.cleanUp() }

        let source = try fixture.makeVirtualMachine()
        let entriesBefore = try FileManager.default.contentsOfDirectory(atPath: source.bundleURL.path).sorted()

        _ = try BaseImageCreator().createBaseImage(from: source, at: fixture.baseURL("Base"))

        let after = try VBVirtualMachine(bundleURL: source.bundleURL, isNewInstall: false, createIfNeeded: false)
        #expect(after.configuration == source.configuration)
        #expect(after.uuid == source.uuid)
        #expect(try FileManager.default.contentsOfDirectory(atPath: source.bundleURL.path).sorted() == entriesBefore)
        #expect(try Data(contentsOf: source.bundleURL.appendingPathComponent("Disk.img")) == BaseImageFixture.diskContents)
    }

    @Test func templateLeavesOutWhatBelongsToTheOriginalAlone() throws {
        defer { fixture.cleanUp() }

        let source = try fixture.makeVirtualMachine { $0.configuration.provisioningEnabled = true }
        let baseImage = try BaseImageCreator().createBaseImage(from: source, at: fixture.baseURL("Base"))

        let template = try baseImage.loadConfigurationTemplate()
        #expect(template.provisioning == nil)
        #expect(!template.provisioningEnabled)
        #expect(template.hardware.storageDevices.count == 1)
        #expect(template.hardware.storageDevices.first?.isBootVolume == true)
        #expect(template.hardware.cpuCount == source.configuration.hardware.cpuCount)
    }

    @Test func nameThatIsTakenIsRefused() throws {
        defer { fixture.cleanUp() }

        let source = try fixture.makeVirtualMachine()
        _ = try BaseImageCreator().createBaseImage(from: source, at: fixture.baseURL("Base"))

        #expect(throws: BaseImageError.nameInUse("Base")) {
            try BaseImageCreator().createBaseImage(from: source, at: fixture.baseURL("Base"))
        }
    }

    @Test func virtualMachinesThatCanNotBecomeBaseImagesAreRefused() throws {
        defer { fixture.cleanUp() }

        let linux = try fixture.makeVirtualMachine(named: "Linux") { $0.configuration.systemType = .linux }
        #expect(BaseImageCreator.ineligibilityReason(for: linux) != nil)

        let installing = try fixture.makeVirtualMachine(named: "Installing") { $0.metadata.installFinished = false }
        #expect(BaseImageCreator.ineligibilityReason(for: installing) != nil)

        let external = try fixture.makeVirtualMachine(named: "External") {
            $0.configuration.hardware.storageDevices[0].backing = .customImage(URL(fileURLWithPath: "/tmp/Somewhere.img"))
        }
        #expect(BaseImageCreator.ineligibilityReason(for: external) != nil)

        let resizing = try fixture.makeVirtualMachine(named: "Resizing") {
            var image = VBManagedDiskImage(id: "__BOOT__", filename: "Disk", size: 4096, format: .raw)
            image.resizePending = true
            $0.configuration.hardware.storageDevices[0].backing = .managedImage(image)
        }
        #expect(BaseImageCreator.ineligibilityReason(for: resizing) != nil)

        let saved = try fixture.makeVirtualMachine(named: "Saved")
        try fixture.saveSession(in: saved, diskName: "Disk.img")
        let savedReloaded = try VBVirtualMachine(bundleURL: saved.bundleURL, isNewInstall: false, createIfNeeded: false)
        #expect(BaseImageCreator.ineligibilityReason(for: savedReloaded) != nil)
        #expect(throws: BaseImageError.self) {
            try BaseImageCreator().createBaseImage(from: saved, at: fixture.baseURL("From Saved"))
        }

        let baseImage = try fixture.makeBaseImage()
        let linked = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))
        #expect(BaseImageCreator.ineligibilityReason(for: linked) != nil)

        let eligible = try fixture.makeVirtualMachine(named: "Eligible")
        #expect(BaseImageCreator.ineligibilityReason(for: eligible) == nil)
    }

    @Test func failureAtAnyStepLeavesNoBaseImageBehind() throws {
        defer { fixture.cleanUp() }

        let source = try fixture.makeVirtualMachine()
        let destinationURL = fixture.baseURL("Base")

        let probe = FaultInjectingFileSystem()
        _ = try BaseImageCreator(fileSystem: probe).createBaseImage(from: source, at: destinationURL)
        let operations = probe.operationCount
        try FileManager.default.removeItem(at: destinationURL)

        let entriesBefore = try fixture.visibleEntries()

        for mode in [FaultInjectingFileSystem.Mode.transient, .crash] {
            for step in 1...operations {
                let fileSystem = FaultInjectingFileSystem()
                fileSystem.failingOperation = step
                fileSystem.mode = mode

                #expect(throws: (any Error).self, "step \(step) \(mode)") {
                    try BaseImageCreator(fileSystem: fileSystem).createBaseImage(from: source, at: destinationURL)
                }

                /// Anything a crash leaves behind is hidden, so it's never listed as a base image.
                #expect(try fixture.visibleEntries() == entriesBefore, "step \(step) \(mode)")
                #expect(fixture.store.baseImages().isEmpty, "step \(step) \(mode)")
                try fixture.removeHiddenEntries()
            }
        }
    }
}

// MARK: - Finding Base Images

struct BaseImageStoreTests {
    private let fixture: BaseImageFixture

    init() throws {
        fixture = try BaseImageFixture()
    }

    @Test func baseImageIsFoundAfterBeingRenamed() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage(named: "Before")
        let reference = baseImage.reference

        try FileManager.default.moveItem(at: baseImage.bundleURL, to: fixture.baseURL("After"))

        let resolved = try fixture.store.resolve(reference)
        #expect(resolved.id == baseImage.id)
        #expect(resolved.name == "After")
    }

    @Test func baseImageOutsideOfTheLibraryIsFoundWhereItWas() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let elsewhereURL = fixture.rootURL.appendingPathComponent("Elsewhere.\(VBBaseImage.bundleExtension)", isDirectory: true)
        try FileManager.default.moveItem(at: baseImage.bundleURL, to: elsewhereURL)

        #expect(throws: BaseImageError.baseImageNotFound("Base")) {
            try fixture.store.resolve(baseImage.reference)
        }

        let reference = VBBaseImageReference(id: baseImage.id, name: "Base", lastKnownURL: elsewhereURL)
        #expect(try fixture.store.resolve(reference).bundleURL == elsewhereURL)
    }

    @Test func bundleThatIsNotTheReferencedBaseImageIsNotUsedInItsPlace() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage(named: "Impostor")
        let reference = VBBaseImageReference(id: UUID(), name: "Wanted", lastKnownURL: baseImage.bundleURL)

        #expect(throws: BaseImageError.baseImageNotFound("Wanted")) {
            try fixture.store.resolve(reference)
        }
    }

    @Test func bundleThatCanNotBeReadIsLeftOut() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        try FileManager.default.createDirectory(at: fixture.baseURL("Broken"), withIntermediateDirectories: true)

        #expect(fixture.store.baseImages().map(\.id) == [baseImage.id])
    }

    @Test func baseImageWhoseDiskChangedIsNotTrusted() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: baseImage.diskImageURL.path)
        try Data("something else entirely".utf8).write(to: baseImage.diskImageURL)
        #expect(throws: BaseImageError.baseImageChanged("Base")) { try baseImage.verifyDiskImage() }

        try FileManager.default.removeItem(at: baseImage.diskImageURL)
        #expect(throws: BaseImageError.diskImageMissing("Base")) { try baseImage.verifyDiskImage() }
    }
}

// MARK: - Creating a Virtual Machine From a Base Image

struct LinkedVirtualMachineProvisioningTests {
    private let fixture: BaseImageFixture

    init() throws {
        fixture = try BaseImageFixture()
    }

    @Test func virtualMachineIsLinkedToTheBaseImageInsteadOfCopyingItsDisk() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))

        let linked = try #require(try vm.bootDevice.linkedImage)
        #expect(linked.base.id == baseImage.id)
        #expect(linked.overlay.format == .asif)
        #expect(linked.overlay.size == baseImage.metadata.disk.size)
        #expect(vm.baseImageReference?.id == baseImage.id)
        #expect(vm.storageDevices.count == 1)

        #expect(vm.diskImageURL(for: try vm.bootDevice).lastPathComponent == "Disk.asif")
        #expect(try vm.bootDiskImage == linked.overlay)

        /// Nothing of the disk is in the bundle until the virtual machine starts up for the first time.
        let entries = try FileManager.default.contentsOfDirectory(atPath: vm.bundleURL.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(entries == ["AuxiliaryStorage", "HardwareModel", "MachineIdentifier"])

        #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage)
        #expect(try Data(contentsOf: vm.hardwareModelURL) == BaseImageFixture.hardwareModel)

        #expect(vm.metadata.installFinished)
        #expect(!vm.needsInstall)
        #expect(vm.savedSession == nil)
    }

    @Test func virtualMachinesFromTheSameBaseImageCanBeToldApart() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let template = try baseImage.loadConfigurationTemplate()
        let first = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("First"))
        let second = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Second"))

        #expect(first.uuid != second.uuid)
        #expect(try Data(contentsOf: first.machineIdentifierURL) != Data(contentsOf: second.machineIdentifierURL))

        let addresses = [template, first.configuration, second.configuration].map { $0.hardware.networkDevices.map(\.macAddress) }
        #expect(Set(addresses).count == 3)
        #expect(first.configuration.provisioningUUID != second.configuration.provisioningUUID)

        #expect(first.configuration.hardware.cpuCount == template.hardware.cpuCount)
        #expect(first.configuration.hardware.memorySize == template.hardware.memorySize)
    }

    @Test func nameThatIsTakenIsRefused() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        _ = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))

        #expect(throws: VBVirtualMachine.BundleAlreadyExistsError.self) {
            try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))
        }
    }

    @Test func failureAtAnyStepLeavesNoVirtualMachineBehind() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let destinationURL = fixture.vmURL("Linked")

        let probe = FaultInjectingFileSystem()
        _ = try fixture.provisioner(fileSystem: probe).createVirtualMachine(from: baseImage, at: destinationURL)
        let operations = probe.operationCount
        try FileManager.default.removeItem(at: destinationURL)

        let entriesBefore = try fixture.visibleEntries()

        for mode in [FaultInjectingFileSystem.Mode.transient, .crash] {
            for step in 1...operations {
                let fileSystem = FaultInjectingFileSystem()
                fileSystem.failingOperation = step
                fileSystem.mode = mode

                #expect(throws: (any Error).self, "step \(step) \(mode)") {
                    try fixture.provisioner(fileSystem: fileSystem).createVirtualMachine(from: baseImage, at: destinationURL)
                }

                #expect(try fixture.visibleEntries() == entriesBefore, "step \(step) \(mode)")
                try fixture.removeHiddenEntries()
            }
        }
    }

    @Test func configurationCopiedFromLinkedVirtualMachineGetsDiskOfItsOwn() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))

        let copy = try vm.configuration.duplicate()
        let bootDevice = try #require(copy.hardware.storageDevices.first)

        guard case .managedImage(let image) = bootDevice.backing else {
            Issue.record("the copied configuration is still linked to the base image")
            return
        }
        #expect(image.size == baseImage.metadata.disk.size)
        #expect(copy.baseImageReferences.isEmpty)
    }
}

// MARK: - Resetting

struct LinkedVirtualMachineResetTests {
    private let fixture: BaseImageFixture

    private static let overlayContents = Data("everything the virtual machine wrote".utf8)
    private static let changedAuxiliaryStorage = Data("boot configuration after a software update".utf8)

    init() throws {
        fixture = try BaseImageFixture()
    }

    /// A virtual machine that has been used since it was created from the base image.
    private func makeUsedVirtualMachine(from baseImage: VBBaseImage) throws -> VBVirtualMachine {
        let vm = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))

        try Self.overlayContents.write(to: vm.bundleURL.appendingPathComponent("Disk.asif"))
        try Self.changedAuxiliaryStorage.write(to: vm.auxiliaryStorageURL)

        return vm
    }

    private func overlayURL(of vm: VBVirtualMachine) -> URL { vm.bundleURL.appendingPathComponent("Disk.asif") }

    @Test func resetDiscardsEverythingTheVirtualMachineChanged() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try makeUsedVirtualMachine(from: baseImage)
        try fixture.saveSession(in: vm, diskName: "Disk.asif")
        let machineIdentifier = try Data(contentsOf: vm.machineIdentifierURL)

        try LinkedVMResetter(baseImages: fixture.store).reset(vm)

        let after = try VBVirtualMachine(bundleURL: vm.bundleURL, isNewInstall: false, createIfNeeded: false)

        #expect(!FileManager.default.fileExists(atPath: overlayURL(of: vm).path))
        #expect(try Data(contentsOf: after.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage)
        #expect(after.savedSession == nil)

        /// It's still the same virtual machine.
        #expect(try Data(contentsOf: after.machineIdentifierURL) == machineIdentifier)
        #expect(after.uuid == vm.uuid)
        #expect(after.configuration == vm.configuration)

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: vm.bundleURL.path).filter { $0.hasPrefix(".reset-") }
        #expect(leftovers.isEmpty)

        /// The base image is not touched.
        #expect(try Data(contentsOf: baseImage.diskImageURL) == BaseImageFixture.diskContents)
    }

    @Test func virtualMachineThatWasNeverStartedCanBeReset() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try fixture.provisioner().createVirtualMachine(from: baseImage, at: fixture.vmURL("Linked"))

        try LinkedVMResetter(baseImages: fixture.store).reset(vm)

        #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage)
    }

    @Test func nothingIsDiscardedWhenTheBaseImageIsMissing() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try makeUsedVirtualMachine(from: baseImage)
        try FileManager.default.removeItem(at: baseImage.bundleURL)

        #expect(throws: BaseImageError.baseImageNotFound("Base")) {
            try LinkedVMResetter(baseImages: fixture.store).reset(vm)
        }

        #expect(try Data(contentsOf: overlayURL(of: vm)) == Self.overlayContents)
        #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == Self.changedAuxiliaryStorage)
    }

    @Test func virtualMachineWithDiskOfItsOwnCanNotBeReset() throws {
        defer { fixture.cleanUp() }

        let vm = try fixture.makeVirtualMachine()

        #expect(throws: BaseImageError.notLinked("Original")) {
            try LinkedVMResetter(baseImages: fixture.store).reset(vm)
        }
        #expect(try Data(contentsOf: vm.bundleURL.appendingPathComponent("Disk.img")) == BaseImageFixture.diskContents)
    }

    @Test func failureAtAnyStepLeavesTheDiskAsItWas() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try makeUsedVirtualMachine(from: baseImage)

        let probe = FaultInjectingFileSystem()
        try LinkedVMResetter(baseImages: fixture.store, fileSystem: probe).reset(vm)
        let operations = probe.operationCount

        for step in 1...operations {
            try Self.overlayContents.write(to: overlayURL(of: vm))
            try Self.changedAuxiliaryStorage.write(to: vm.auxiliaryStorageURL)

            let fileSystem = FaultInjectingFileSystem()
            fileSystem.failingOperation = step

            do {
                try LinkedVMResetter(baseImages: fixture.store, fileSystem: fileSystem).reset(vm)

                /// Only cleaning up after a completed reset is allowed to fail without it counting as a failure.
                #expect(!FileManager.default.fileExists(atPath: overlayURL(of: vm).path), "step \(step)")
                #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage, "step \(step)")
            } catch {
                #expect(try Data(contentsOf: overlayURL(of: vm)) == Self.overlayContents, "step \(step)")
                #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == Self.changedAuxiliaryStorage, "step \(step)")
            }
        }
    }

    @Test func resetThatWasInterruptedIsFinishedByResettingAgain() throws {
        defer { fixture.cleanUp() }

        let baseImage = try fixture.makeBaseImage()
        let vm = try makeUsedVirtualMachine(from: baseImage)

        let probe = FaultInjectingFileSystem()
        try LinkedVMResetter(baseImages: fixture.store, fileSystem: probe).reset(vm)
        let operations = probe.operationCount

        for step in 1...operations {
            try Self.overlayContents.write(to: overlayURL(of: vm))
            try Self.changedAuxiliaryStorage.write(to: vm.auxiliaryStorageURL)

            let fileSystem = FaultInjectingFileSystem()
            fileSystem.failingOperation = step
            fileSystem.mode = .crash

            try? LinkedVMResetter(baseImages: fixture.store, fileSystem: fileSystem).reset(vm)

            try LinkedVMResetter(baseImages: fixture.store).reset(vm)

            #expect(!FileManager.default.fileExists(atPath: overlayURL(of: vm).path), "step \(step)")
            #expect(try Data(contentsOf: vm.auxiliaryStorageURL) == BaseImageFixture.auxiliaryStorage, "step \(step)")

            let leftovers = try FileManager.default.contentsOfDirectory(atPath: vm.bundleURL.path).filter { $0.hasPrefix(".reset-") }
            #expect(leftovers.isEmpty, "step \(step)")
        }
    }
}

// MARK: - Storage Model

struct LinkedDiskImageModelTests {
    /// What the storage device looked like before disk images could be linked to a base image.
    private struct LegacyStorageDevice: Codable {
        enum BackingStore: Codable {
            case managedImage(VBManagedDiskImage)
            case customImage(URL)
        }

        var id: String
        var isBootVolume: Bool
        var isReadOnly: Bool
        var isUSBMassStorageDevice: Bool
        var backing: BackingStore
    }

    private func roundTrip<Input: Encodable, Output: Decodable>(_ value: Input, as type: Output.Type) throws -> Output {
        try PropertyListDecoder().decode(type, from: PropertyListEncoder().encode(value))
    }

    @Test func storageDevicesFromBeforeLinkedDiskImagesDecodeTheSame() throws {
        let image = VBManagedDiskImage(id: "__BOOT__", filename: "Disk", size: 64 * .storageGigabyte, format: .raw)

        let managed = try roundTrip(
            LegacyStorageDevice(id: "boot", isBootVolume: true, isReadOnly: false, isUSBMassStorageDevice: false, backing: .managedImage(image)),
            as: VBStorageDevice.self
        )
        #expect(managed.backing == .managedImage(image))
        #expect(managed.isBootVolume)

        let customURL = URL(fileURLWithPath: "/Volumes/External/Data.img")
        let custom = try roundTrip(
            LegacyStorageDevice(id: "data", isBootVolume: false, isReadOnly: true, isUSBMassStorageDevice: true, backing: .customImage(customURL)),
            as: VBStorageDevice.self
        )
        #expect(custom.backing == .customImage(customURL))
        #expect(custom.isReadOnly)
    }

    @Test func storageDevicesWithoutLinkedDiskImagesAreStillReadByOlderVersions() throws {
        let device = VBStorageDevice.defaultBootDevice

        let legacy = try roundTrip(device, as: LegacyStorageDevice.self)
        #expect(legacy.id == device.id)
    }

    @Test func linkedDiskImageSurvivesBeingSaved() throws {
        let reference = VBBaseImageReference(id: UUID(), name: "Base", lastKnownURL: URL(fileURLWithPath: "/Library/Base.vbbase"))
        let device = VBStorageDevice(
            isBootVolume: true,
            isReadOnly: false,
            isUSBMassStorageDevice: false,
            backing: .linkedImage(.bootImage(base: reference, size: 64 * .storageGigabyte))
        )

        let decoded = try roundTrip(device, as: VBStorageDevice.self)

        #expect(decoded == device)
        #expect(decoded.linkedImage?.base == reference)
        #expect(!decoded.canBeResized)
    }

    /// An overlay is not a usable disk without its base image, so a version that doesn't know about base images
    /// must refuse the virtual machine instead of starting it up from the overlay alone.
    @Test func linkedDiskImageIsRefusedByOlderVersions() throws {
        let reference = VBBaseImageReference(id: UUID(), name: "Base")
        let device = VBStorageDevice(
            isBootVolume: true,
            isReadOnly: false,
            isUSBMassStorageDevice: false,
            backing: .linkedImage(.bootImage(base: reference, size: 1024))
        )

        #expect(throws: DecodingError.self) {
            try roundTrip(device, as: LegacyStorageDevice.self)
        }
    }
}
