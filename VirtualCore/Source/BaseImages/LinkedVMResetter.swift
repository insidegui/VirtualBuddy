import Foundation

/// Returns a virtual machine that's linked to a base image to the state of its base image, discarding everything it has written since.
///
/// The virtual machine keeps its identity and its configuration. What it loses is its overlay, its saved session,
/// and its boot configuration, which has to match the operating system on the base image again.
struct LinkedVMResetter: Sendable {
    let fileSystem: SavedSessionFileSystem
    let baseImages: VBBaseImageStore

    init(baseImages: VBBaseImageStore, fileSystem: SavedSessionFileSystem = DefaultSavedSessionFileSystem()) {
        self.baseImages = baseImages
        self.fileSystem = fileSystem
    }

    private static let workDirectoryPrefix = ".reset-"

    /// A failure puts the disk back the way it was. The saved session may be gone by then, which is the same as having discarded it.
    ///
    /// The disk and the boot configuration are two files that can't be replaced in a single step. If resetting is interrupted between
    /// the two, such as by a power loss, the virtual machine is left with one but not the other, and resetting it again finishes the job.
    func reset(_ vm: VBVirtualMachine, expected: VMClaim? = nil) throws {
        if let expected {
            let current = try VBVirtualMachine(bundleURL: vm.bundleURL, createIfNeeded: false)
            try expected.verify(current, store: baseImages)
        }
        let linkedDevices = vm.storageDevices.filter { $0.linkedImage != nil }

        guard let bootImage = (try? vm.bootDevice)?.linkedImage else {
            throw BaseImageError.notLinked(vm.name)
        }

        /// Without the base image there's nothing to go back to, so nothing is discarded before it's known to be there.
        let baseImage = try baseImages.resolve(bootImage.base)
        if let expected, try ReservationBase(baseImage) != expected.base { throw VMReservationError.lost }
        try baseImage.verifyDiskImage()

        let workURL = vm.bundleURL.appending(path: "\(Self.workDirectoryPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        var displaced = [(original: URL, displaced: URL)]()

        do {
            /// Whatever a reset that was interrupted left behind had already been discarded.
            for url in try fileSystem.contentsOfDirectory(at: vm.bundleURL) where url.lastPathComponent.hasPrefix(Self.workDirectoryPrefix) {
                try fileSystem.remove(url)
            }

            try fileSystem.createDirectory(workURL)

            let stagedAuxiliaryStorageURL = workURL.appending(path: "AuxiliaryStorage")
            try fileSystem.copy(from: baseImage.auxiliaryStorageURL, to: stagedAuxiliaryStorageURL)

            /// The saved session describes disks that are about to be gone.
            try SavedSessionStorage(bundleURL: vm.bundleURL, fileSystem: fileSystem).discard()

            for (index, device) in linkedDevices.enumerated() {
                let overlayURL = vm.diskImageURL(for: device)
                guard fileSystem.exists(overlayURL) else { continue }

                let displacedURL = workURL.appending(path: "Overlay-\(index)")
                try fileSystem.move(from: overlayURL, to: displacedURL, replacingExisting: false)
                displaced.append((overlayURL, displacedURL))
            }

            try fileSystem.move(from: stagedAuxiliaryStorageURL, to: vm.auxiliaryStorageURL, replacingExisting: true)
        } catch {
            for item in displaced {
                try? fileSystem.move(from: item.displaced, to: item.original, replacingExisting: false)
            }
            try? fileSystem.remove(workURL)
            throw error
        }

        /// The reset is complete. What's left in the work directory is only what was discarded.
        try? fileSystem.remove(workURL)
    }
}
