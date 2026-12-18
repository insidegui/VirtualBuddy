import Foundation
import Virtualization

/// Creates a virtual machine that's linked to a base image.
///
/// Nothing is copied from the base image's disk, so this takes almost no time or space. The virtual machine gets a machine identifier
/// and network addresses of its own, which is what lets virtual machines created from the same base image run at the same time.
///
/// Like a duplicate, the virtual machine is built under a hidden name and only moved into place once it's complete.
struct LinkedVMProvisioner: Sendable {
    let fileSystem: SavedSessionFileSystem
    let makeMachineIdentifier: @Sendable () -> Data
    let makeMACAddress: @Sendable () -> String

    init(fileSystem: SavedSessionFileSystem = DefaultSavedSessionFileSystem(),
         makeMachineIdentifier: @escaping @Sendable () -> Data = { VZMacMachineIdentifier().dataRepresentation },
         makeMACAddress: @escaping @Sendable () -> String = { VZMACAddress.randomLocallyAdministered().string.uppercased() }) {
        self.fileSystem = fileSystem
        self.makeMachineIdentifier = makeMachineIdentifier
        self.makeMACAddress = makeMACAddress
    }

    /// The configuration of a new virtual machine created from the base image.
    func configuration(for baseImage: VBBaseImage) throws -> VBMacConfiguration {
        var configuration = try baseImage.loadConfigurationTemplate()

        configuration.provisioningUUID = UUID()

        configuration.hardware.networkDevices = configuration.hardware.networkDevices.map { device in
            var device = device
            device.macAddress = makeMACAddress()
            return device
        }

        configuration.hardware.storageDevices = [
            VBStorageDevice(
                isBootVolume: true,
                isReadOnly: false,
                isUSBMassStorageDevice: false,
                backing: .linkedImage(.bootImage(base: baseImage.reference, size: baseImage.metadata.disk.size))
            )
        ]

        return configuration
    }

    /// - Returns: The virtual machine at its destination. Its overlay is created the first time it starts up.
    func createVirtualMachine(from baseImage: VBBaseImage, at destinationURL: URL) throws -> VBVirtualMachine {
        let model = try prepare(from: baseImage, at: destinationURL)
        do {
            return try publish(model, at: destinationURL)
        } catch {
            try? fileSystem.remove(model.bundleURL)
            throw error
        }
    }

    /// The directory identity and UUID are final before the bundle becomes visible.
    func prepare(from baseImage: VBBaseImage, at destinationURL: URL) throws -> VBVirtualMachine {
        guard !fileSystem.exists(destinationURL) else {
            throw VBVirtualMachine.BundleAlreadyExistsError()
        }

        try baseImage.verifyDiskImage()

        let configuration = try configuration(for: baseImage)

        let workURL = destinationURL
            .deletingLastPathComponent()
            .appending(path: ".creating-\(UUID().uuidString).\(VBVirtualMachine.bundleExtension)", directoryHint: .isDirectory)

        do {
            let metadataDirectoryURL = VBVirtualMachine.metadataDirectoryURL(for: workURL)
            try fileSystem.createDirectory(metadataDirectoryURL)

            var model = try VBVirtualMachine(bundleURL: workURL, isNewInstall: false, createIfNeeded: false)
            model.configuration = configuration
            model.metadata = VBVirtualMachine.Metadata(installFinished: true)

            /// The operating system on the base image was installed for this hardware model, with this boot configuration.
            try fileSystem.copy(from: baseImage.hardwareModelURL, to: model.hardwareModelURL)
            try fileSystem.copy(from: baseImage.auxiliaryStorageURL, to: model.auxiliaryStorageURL)
            try fileSystem.writeDurably(makeMachineIdentifier(), to: model.machineIdentifierURL)

            /// Until it has been started for the first time, the virtual machine looks like its base image.
            for artworkName in [VBVirtualMachine.thumbnailFileName, VBVirtualMachine.screenshotFileName] {
                let artworkURL = baseImage.metadataDirectoryURL.appendingPathComponent(artworkName)
                guard fileSystem.exists(artworkURL) else { continue }
                try fileSystem.copy(from: artworkURL, to: metadataDirectoryURL.appendingPathComponent(artworkName))
            }

            try model.saveMetadata()

            return model
        } catch {
            try? fileSystem.remove(workURL)
            throw error
        }
    }

    func publish(_ model: VBVirtualMachine, at destinationURL: URL) throws -> VBVirtualMachine {
        try fileSystem.move(from: model.bundleURL, to: destinationURL, replacingExisting: false)
        return try VBVirtualMachine(bundleURL: destinationURL, isNewInstall: false, createIfNeeded: false)
    }
}
