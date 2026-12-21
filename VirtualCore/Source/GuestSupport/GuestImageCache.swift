import Foundation
import CryptoKit
import BuddyFoundation

/// Keeps this image available for subsequent VM starts and for saving the media of a running VM.
/// Other hosts sharing this library prune only files they can lock exclusively.
struct PreparedGuestImage {
    private let file: FileHandle
    private let identity: stat
    private let url: URL

    init(at url: URL, publishingTo destination: URL? = nil) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size.isMultiple(of: 512) else {
            throw Failure("The guest disk image is incomplete.")
        }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        identity = info
        self.url = destination ?? url
    }

    /// An installation can disappear or be replaced between preparation and attachment.
    var currentURL: URL? {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              info.st_dev == identity.st_dev, info.st_ino == identity.st_ino,
              info.st_size == identity.st_size,
              info.st_mtimespec.tv_sec == identity.st_mtimespec.tv_sec,
              info.st_mtimespec.tv_nsec == identity.st_mtimespec.tv_nsec else { return nil }
        return url
    }
}

struct GuestImageCache {
    let directory: URL

    /// Bind the actual bytes of the finished image to the full bundle digest. A filename alone
    /// doesn't detect a truncated image or another build copied over the top of this one.
    private static let attribute = "codes.rambo.VirtualBuddy.GuestImage"

    private struct Receipt: Codable, Equatable {
        let bundleDigest: String
        let imageDigest: Data

        init(image: URL, name: EmbeddedGuestImageName) throws {
            bundleDigest = name.digest
            imageDigest = Data(SHA256.hash(data: try Data(contentsOf: image, options: .mappedIfSafe)))
        }
    }

    func existing(_ name: EmbeddedGuestImageName) -> PreparedGuestImage? {
        let url = directory.appendingPathComponent(name.fileName)
        guard let image = try? PreparedGuestImage(at: url),
              let receipt: Receipt = url.vb_decodeExtendedAttribute(forKey: Self.attribute),
              receipt.bundleDigest == name.digest,
              let actual = try? Receipt(image: url, name: name), actual == receipt,
              image.currentURL != nil else { return nil }
        return image
    }

    /// Use a new staging area for each attempt so a stuck mount or an interrupted copy can't block a retry.
    func generate(_ name: EmbeddedGuestImageName, using generate: (URL) async throws -> Void) async throws -> PreparedGuestImage {
        let staging = directory.appendingPathComponent("staging_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let image = staging.appendingPathComponent(name.fileName)
        defer {
            // Never recursively delete a mount point if ejecting the image failed.
            try? FileManager.default.removeItem(at: image)
            rmdir(staging.path)
        }

        try await generate(staging)
        let destination = directory.appendingPathComponent(name.fileName)
        let prepared = try PreparedGuestImage(at: image, publishingTo: destination)
        let receipt = try Receipt(image: image, name: name)
        try image.vb_encodeExtendedAttribute(receipt, forKey: Self.attribute)
        guard rename(image.path, destination.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return prepared
    }

    func prune(keeping name: EmbeddedGuestImageName) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files where name.supersedes(file.lastPathComponent) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { continue }
            // Only remove the inode we locked, never a replacement or a directory.
            var locked = stat(), current = stat()
            guard fstat(descriptor, &locked) == 0, lstat(file.path, &current) == 0,
                  current.st_dev == locked.st_dev, current.st_ino == locked.st_ino else { continue }
            if unlink(file.path) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
    }
}
