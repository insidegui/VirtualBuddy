import Foundation
import Testing
import DiskImageKit
import Virtualization
@testable import VirtualCore

/// Exercises linked disk images with real disk images, which is the only way to know that DiskImageKit agrees with what VirtualBuddy does.
struct LinkedDiskImageStackTests {
    private let rootURL: URL
    private let libraryURL: URL

    private static let blockCount = 16 * 1024 * 1024 / 512
    private static let capacity = UInt64(16 * 1024 * 1024)

    init() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("LinkedDiskImageStackTests-\(UUID().uuidString)", isDirectory: true)
        libraryURL = rootURL.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: rootURL)
    }

    private var store: VBBaseImageStore { VBBaseImageStore(libraryURL: libraryURL) }

    private func url(_ name: String) -> URL { rootURL.appendingPathComponent(name) }

    @available(macOS 27.0, *)
    private func makeASIFImage(at url: URL) throws {
        _ = try DiskImage(creating: .asif(url: url, blockCount: Self.blockCount, blockSize: .bytes512))
    }

    @available(macOS 27.0, *)
    private func stack(base: URL, overlay: URL, allowsOverlayCreation: Bool = true) -> LinkedDiskImageStack {
        LinkedDiskImageStack(baseImageName: "Base", baseImageURL: base, overlayURL: overlay, allowsOverlayCreation: allowsOverlayCreation)
    }

    /// A virtual machine with a real boot disk in the given format, and a base image created from it.
    @available(macOS 27.0, *)
    private func makeBaseImage(format: VBManagedDiskImage.Format) throws -> VBBaseImage {
        var source = try VBVirtualMachine(bundleURL: libraryURL.appendingPathComponent("Source.vbvm", isDirectory: true), isNewInstall: true)
        source.metadata.installFinished = true

        let image = VBManagedDiskImage(id: "__BOOT__", filename: "Disk", size: Self.capacity, format: format)
        source.configuration.hardware.storageDevices = [
            VBStorageDevice(isBootVolume: true, isReadOnly: false, isUSBMassStorageDevice: false, backing: .managedImage(image))
        ]
        try source.saveMetadata()

        let diskURL = source.diskImageURL(for: image)
        switch format {
        case .asif:
            try makeASIFImage(at: diskURL)
        default:
            _ = try DiskImage(creating: .raw(url: diskURL, blockCount: Self.blockCount))
        }

        try Data("aux".utf8).write(to: source.auxiliaryStorageURL)
        try Data("hardware model".utf8).write(to: source.hardwareModelURL)
        try Data("machine identifier".utf8).write(to: source.machineIdentifierURL)

        return try BaseImageCreator().createBaseImage(from: source, at: libraryURL.appendingPathComponent("Base.vbbase", isDirectory: true))
    }

    // MARK: Stacking

    @Test @available(macOS 27.0, *)
    func overlayIsCreatedOnTopOfTheBaseImage() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))

        let image = try stack(base: url("Base.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)

        #expect(image.format == .stack)
        #expect(UInt64(image.size) == Self.capacity)
        #expect(FileManager.default.fileExists(atPath: url("Overlay.asif").path))
    }

    @Test @available(macOS 27.0, *)
    func overlayThatExistsIsUsedAgain() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))
        _ = try stack(base: url("Base.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)

        /// Not allowing creation proves that the overlay is opened and not made anew.
        let image = try stack(base: url("Base.asif"), overlay: url("Overlay.asif"), allowsOverlayCreation: false).makeDiskImage(readOnly: false)

        #expect(image.format == .stack)
    }

    @Test @available(macOS 27.0, *)
    func overlayIsNotCreatedWhenThatIsNotAllowed() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))

        #expect(throws: BaseImageError.overlayMissing) {
            _ = try stack(base: url("Base.asif"), overlay: url("Overlay.asif"), allowsOverlayCreation: false).makeDiskImage(readOnly: false)
        }
        #expect(!FileManager.default.fileExists(atPath: url("Overlay.asif").path))
    }

    @Test @available(macOS 27.0, *)
    func baseImageThatCanNotBeWrittenToIsStillUsable() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url("Base.asif").path)

        let first = try stack(base: url("Base.asif"), overlay: url("First.asif")).makeDiskImage(readOnly: false)
        /// Virtual machines created from the same base image run at the same time.
        let second = try stack(base: url("Base.asif"), overlay: url("Second.asif")).makeDiskImage(readOnly: false)

        #expect(first.format == .stack)
        #expect(second.format == .stack)
    }

    @Test @available(macOS 27.0, *)
    func overlayOfAnotherBaseImageIsRefused() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))
        try makeASIFImage(at: url("Other.asif"))
        _ = try stack(base: url("Base.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)

        #expect(throws: BaseImageError.baseImageChanged("Base")) {
            _ = try stack(base: url("Other.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)
        }
    }

    @Test @available(macOS 27.0, *)
    func missingBaseImageIsReportedAsSuch() throws {
        defer { cleanUp() }

        #expect(throws: BaseImageError.diskImageMissing("Base")) {
            _ = try stack(base: url("Base.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)
        }
        #expect(!FileManager.default.fileExists(atPath: url("Overlay.asif").path))
    }

    @Test @available(macOS 27.0, *)
    func readOnlyDiskWithoutOverlayIsTheBaseImageItself() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))

        let image = try stack(base: url("Base.asif"), overlay: url("Overlay.asif"), allowsOverlayCreation: false).makeDiskImage(readOnly: true)

        #expect(image.format == .asif)
        #expect(!FileManager.default.fileExists(atPath: url("Overlay.asif").path))
    }

    /// Saving a session clones the overlay, and resuming puts a clone of it back in place.
    @Test @available(macOS 27.0, *)
    func overlayReplacedByCloneOfItselfStillBelongsToItsBaseImage() throws {
        defer { cleanUp() }

        try makeASIFImage(at: url("Base.asif"))
        _ = try stack(base: url("Base.asif"), overlay: url("Overlay.asif")).makeDiskImage(readOnly: false)

        let fileSystem = DefaultSavedSessionFileSystem()
        try fileSystem.clone(from: url("Overlay.asif"), to: url("Saved.asif"))
        try fileSystem.move(from: url("Saved.asif"), to: url("Overlay.asif"), replacingExisting: true)

        let image = try stack(base: url("Base.asif"), overlay: url("Overlay.asif"), allowsOverlayCreation: false).makeDiskImage(readOnly: false)

        #expect(image.format == .stack)
    }

    // MARK: Virtual Machines

    @Test(arguments: [VBManagedDiskImage.Format.asif, .raw]) @available(macOS 27.0, *)
    func virtualMachineCreatedFromBaseImageGetsAttachmentForItsOwnOverlay(format: VBManagedDiskImage.Format) throws {
        defer { cleanUp() }

        let baseImage = try makeBaseImage(format: format)
        #expect(baseImage.metadata.disk.format == format)
        #expect(baseImage.metadata.disk.size == Self.capacity)

        let vm = try LinkedVMProvisioner().createVirtualMachine(from: baseImage, at: libraryURL.appendingPathComponent("Linked.vbvm", isDirectory: true))
        let bootDevice = try vm.bootDevice
        let overlayURL = vm.diskImageURL(for: bootDevice)

        /// Resuming a saved session never creates disks, and there's no overlay yet.
        let existing = ExistingStorageDeviceContainer(bundleURL: vm.bundleURL, storageDevices: vm.storageDevices)
        #expect(throws: BaseImageError.overlayMissing) {
            _ = try existing.makeAttachment(for: bootDevice, readOnly: false, guestType: .mac, baseImages: store)
        }

        let attachment = try vm.makeAttachment(for: bootDevice, readOnly: false, guestType: .mac, baseImages: store)

        #expect(attachment.url.standardizedFileURL.path == overlayURL.standardizedFileURL.path)
        #expect(!attachment.isReadOnly)
        #expect(FileManager.default.fileExists(atPath: overlayURL.path))

        _ = try existing.makeAttachment(for: bootDevice, readOnly: false, guestType: .mac, baseImages: store)

        /// The base image is what it was before a virtual machine used it.
        try baseImage.verifyDiskImage()
        #expect(try LinkedDiskImageStack.capacity(ofDiskImageAt: baseImage.diskImageURL) == Self.capacity)
    }

    @Test @available(macOS 27.0, *)
    func virtualMachineWhoseBaseImageIsGoneCanNotGetAnAttachment() throws {
        defer { cleanUp() }

        let baseImage = try makeBaseImage(format: .asif)
        let vm = try LinkedVMProvisioner().createVirtualMachine(from: baseImage, at: libraryURL.appendingPathComponent("Linked.vbvm", isDirectory: true))
        try FileManager.default.removeItem(at: baseImage.bundleURL)

        #expect(throws: BaseImageError.baseImageNotFound("Base")) {
            _ = try vm.makeAttachment(for: try vm.bootDevice, readOnly: false, guestType: .mac, baseImages: store)
        }
    }

    @Test @available(macOS 27.0, *)
    func resetGivesVirtualMachineFreshOverlay() throws {
        defer { cleanUp() }

        let baseImage = try makeBaseImage(format: .asif)
        let vm = try LinkedVMProvisioner().createVirtualMachine(from: baseImage, at: libraryURL.appendingPathComponent("Linked.vbvm", isDirectory: true))
        let bootDevice = try vm.bootDevice
        let overlayURL = vm.diskImageURL(for: bootDevice)

        _ = try vm.makeAttachment(for: bootDevice, readOnly: false, guestType: .mac, baseImages: store)
        #expect(FileManager.default.fileExists(atPath: overlayURL.path))

        try LinkedVMResetter(baseImages: store).reset(vm)
        #expect(!FileManager.default.fileExists(atPath: overlayURL.path))

        _ = try vm.makeAttachment(for: bootDevice, readOnly: false, guestType: .mac, baseImages: store)
        #expect(FileManager.default.fileExists(atPath: overlayURL.path))
    }
}
