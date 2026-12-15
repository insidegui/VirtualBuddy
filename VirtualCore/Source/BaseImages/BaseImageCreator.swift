import Foundation

/// Creates a base image from a virtual machine, leaving the virtual machine exactly as it is.
///
/// The disk is copied in whatever format it has. On a volume that supports cloning the copy is instant and takes no space,
/// which converting it to another format would not be.
///
/// The base image is built under a hidden name next to its destination and only moved into place once it's complete,
/// so that a base image that's visible is always usable.
struct BaseImageCreator: Sendable {
    typealias DiskCapacityReader = @Sendable (_ url: URL, _ format: VBManagedDiskImage.Format) throws -> UInt64

    let fileSystem: SavedSessionFileSystem
    let diskCapacity: DiskCapacityReader

    init(fileSystem: SavedSessionFileSystem = DefaultSavedSessionFileSystem(), diskCapacity: @escaping DiskCapacityReader = Self.readDiskCapacity) {
        self.fileSystem = fileSystem
        self.diskCapacity = diskCapacity
    }

    /// Why a base image can't be created from the virtual machine, or `nil` when it can.
    ///
    /// This only looks at the virtual machine itself. Whether it's running is for the caller to check.
    static func ineligibilityReason(for vm: VBVirtualMachine) -> String? {
        guard vm.configuration.systemType == .mac else {
            return "Base images can only be created from macOS virtual machines."
        }

        guard !vm.needsInstall, vm.metadata.installFinished else {
            return "Finish installing the operating system on “\(vm.name)” before creating a base image from it."
        }

        guard let bootDevice = try? vm.bootDevice else {
            return "“\(vm.name)” has no boot disk."
        }

        switch bootDevice.backing {
        case .linkedImage:
            return "“\(vm.name)” was created from a base image, so it can’t be used to create another one."
        case .customImage:
            return "The boot disk of “\(vm.name)” isn’t managed by VirtualBuddy."
        case .managedImage(let image):
            guard image.format == .raw || image.format == .asif else {
                return "The boot disk of “\(vm.name)” is in a format that base images don’t support."
            }
            guard !image.resizePending else {
                return "The boot disk of “\(vm.name)” is waiting to be resized. Start the virtual machine once before creating a base image from it."
            }
            guard bootDevice.diskImageExists(for: vm) else {
                return "The boot disk of “\(vm.name)” can’t be found."
            }
        }

        guard vm.savedSession == nil else {
            return "“\(vm.name)” has a saved session. Resume it and shut it down before creating a base image from it."
        }

        return nil
    }

    /// The configuration that virtual machines created from the base image start out with.
    static func configurationTemplate(from configuration: VBMacConfiguration) -> VBMacConfiguration {
        var template = configuration

        /// Provisioning sets up the operating system while it's being installed, which a base image is already past.
        /// Its password is in the Keychain for the original virtual machine alone.
        template.provisioningEnabled = false
        template.provisioning = nil

        /// The other disks of the original are not part of the base image.
        template.hardware.storageDevices = configuration.hardware.storageDevices.filter(\.isBootVolume)

        return template
    }

    /// - Returns: The base image at its destination.
    func createBaseImage(from vm: VBVirtualMachine, at destinationURL: URL) throws -> VBBaseImage {
        let name = destinationURL.deletingPathExtension().lastPathComponent

        guard !fileSystem.exists(destinationURL) else {
            throw BaseImageError.nameInUse(name)
        }

        /// An operation that was interrupted before the virtual machine could have run is finished (rolled back) first,
        /// so that the base image is never created from a disk that's halfway through being replaced.
        try SavedSessionStorage(bundleURL: vm.bundleURL, fileSystem: fileSystem).recover()

        let source = try VBVirtualMachine(bundleURL: vm.bundleURL, isNewInstall: false, createIfNeeded: false)

        if let reason = Self.ineligibilityReason(for: source) {
            throw BaseImageError.notEligible(reason)
        }

        let bootImage = try source.bootDiskImage
        let sourceDiskURL = source.diskImageURL(for: bootImage)

        let disk = VBBaseImage.Disk(
            fileName: "Disk.\(bootImage.format.fileExtension)",
            format: bootImage.format,
            size: try diskCapacity(sourceDiskURL, bootImage.format)
        )

        let metadata = VBBaseImage.Metadata(
            uuid: UUID(),
            creationDate: .now,
            sourceName: source.name,
            systemType: source.configuration.systemType,
            guestSystemVersion: source.guestSystemInformation?.information.osVersion,
            guestSystemBuild: source.guestSystemInformation?.information.osBuild,
            disk: disk
        )

        let workURL = destinationURL
            .deletingLastPathComponent()
            .appending(path: ".creating-\(UUID().uuidString).\(VBBaseImage.bundleExtension)", directoryHint: .isDirectory)

        do {
            try fileSystem.createDirectory(VBBaseImage.metadataDirectoryURL(in: workURL))

            let diskURL = workURL.appendingPathComponent(disk.fileName)
            try fileSystem.copy(from: sourceDiskURL, to: diskURL)
            try seal(diskURL)

            try fileSystem.copy(from: source.hardwareModelURL, to: workURL.appendingPathComponent(VBBaseImage.hardwareModelFileName))
            try fileSystem.copy(from: source.auxiliaryStorageURL, to: workURL.appendingPathComponent(VBBaseImage.auxiliaryStorageFileName))

            for artworkName in [VBVirtualMachine.thumbnailFileName, VBVirtualMachine.screenshotFileName] {
                let artworkURL = source.metadataFileURL(artworkName)
                guard fileSystem.exists(artworkURL) else { continue }
                try fileSystem.copy(from: artworkURL, to: VBBaseImage.metadataDirectoryURL(in: workURL).appendingPathComponent(artworkName))
            }

            let template = Self.configurationTemplate(from: source.configuration)
            try fileSystem.writeDurably(PropertyListEncoder.virtualBuddy.encode(template), to: VBBaseImage.configurationURL(in: workURL))
            try fileSystem.writeDurably(PropertyListEncoder.virtualBuddy.encode(metadata), to: VBBaseImage.metadataURL(in: workURL))

            try fileSystem.move(from: workURL, to: destinationURL, replacingExisting: false)
        } catch {
            try? fileSystem.remove(workURL)
            throw error
        }

        return try VBBaseImage(bundleURL: destinationURL)
    }

    /// Nothing ever writes to the disk of a base image. Taking away the permission to makes sure of that.
    private func seal(_ diskURL: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: diskURL.path)
    }

    /// The capacity of a disk image, which for anything but a raw image can't be told from the size of its file.
    static let readDiskCapacity: DiskCapacityReader = { url, format in
        switch format {
        case .raw:
            guard let byteCount = DefaultSavedSessionFileSystem().byteCount(of: url) else {
                throw Failure("The disk image could not be read.")
            }
            return byteCount
        case .asif:
            guard #available(macOS 27.0, *) else { throw BaseImageError.requiresNewerSystem }
            return try LinkedDiskImageStack.capacity(ofDiskImageAt: url)
        case .dmg, .sparse:
            throw VBDiskResizeError.unsupportedImageFormat(format)
        }
    }
}
