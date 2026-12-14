import Foundation
import Virtualization
import DiskImageKit

/// Builds the disk of a virtual machine that's linked to a base image: the virtual machine's own overlay on top of the base image's disk.
///
/// The base image is only ever opened for reading, so that any number of virtual machines can use it at the same time.
@available(macOS 27.0, *)
struct LinkedDiskImageStack {
    /// The name of the base image, for describing what went wrong.
    var baseImageName: String
    var baseImageURL: URL
    var overlayURL: URL
    /// Whether the overlay may be created when it doesn't exist, which starts the disk out with the contents of the base image.
    var allowsOverlayCreation: Bool

    func makeAttachment(readOnly: Bool, cachingMode: VZDiskImageCachingMode, synchronizationMode: VZDiskImageSynchronizationMode) throws -> VZDiskImageStorageDeviceAttachment {
        try VZDiskImageStorageDeviceAttachment(
            diskImage: makeDiskImage(readOnly: readOnly),
            cachingMode: cachingMode,
            synchronizationMode: synchronizationMode
        )
    }

    /// The capacity in bytes of the disk that a disk image represents.
    static func capacity(ofDiskImageAt url: URL) throws -> UInt64 {
        UInt64(try DiskImage(opening: .open(url: url, mode: .readOnly)).size)
    }

    func makeDiskImage(readOnly: Bool) throws -> DiskImage {
        let base: DiskImage
        do {
            base = try DiskImage(opening: .open(url: baseImageURL, mode: .readOnly))
        } catch let error as POSIXError where error.code == .ENOENT {
            throw BaseImageError.diskImageMissing(baseImageName)
        }

        do {
            if FileManager.default.fileExists(atPath: overlayURL.path) {
                let overlay = try DiskImage(opening: .open(url: overlayURL, mode: readOnly ? .readOnly : .readWrite))
                return try base.appending(overlay)
            }

            /// Nothing has been written yet, so the disk has exactly the contents of the base image.
            if readOnly { return base }

            guard allowsOverlayCreation else { throw BaseImageError.overlayMissing }

            return try base.appending(.asifLayer(url: overlayURL, type: .overlay))
        } catch is IncompatibleStackingError {
            throw BaseImageError.baseImageChanged(baseImageName)
        }
    }
}
