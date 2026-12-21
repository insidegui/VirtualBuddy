import Foundation
import CryptoKit

/// How the disk image for the guest app that's embedded in VirtualBuddy is named.
///
/// The name includes a digest of the guest app, so there's a different image for every build of it.
/// That's what guarantees that the image attached to a virtual machine has the guest app from the build of VirtualBuddy
/// that's running: an image that couldn't be generated is missing, instead of being an older one under the same name.
struct EmbeddedGuestImageName: Hashable, Sendable {
    /// Tells apart the images of release trains that can be installed side by side, empty for release builds.
    let buildSuffix: String
    /// The digest of the guest app, as computed by ``GuestAppBundleDigest``.
    let digest: String

    /// The name of the image without its extension, which is also what its volume's digest file is named after.
    var baseName: String { "VirtualBuddyGuest\(buildSuffix)-\(digest.prefix(Self.digestLength))" }

    var fileName: String { "\(baseName).dmg" }

    /// Enough of the digest to make it practically impossible for two builds to end up with the same name.
    private static let digestLength = 16

    /// Whether a file in the images directory is left over from another build of the embedded guest app in the same release train.
    ///
    /// Besides images named like this one, that covers what earlier versions of VirtualBuddy stored: an image named after
    /// the release train, optionally with the version of the app, alongside a file with its digest that was hidden at first.
    /// Images for other release trains and for guest apps from the catalog are never matched.
    func supersedes(_ fileName: String) -> Bool {
        guard fileName != self.fileName else { return false }

        let suffix = NSRegularExpression.escapedPattern(for: buildSuffix)
        let patterns = [
            "^VirtualBuddyGuest\(suffix)-[0-9a-f]{\(Self.digestLength)}\\.dmg$",
            "^\\.?VirtualBuddyGuest(_[0-9]+(?:\\.[0-9]+)*)?\(suffix)\\.(dmg|digest)$"
        ]

        return patterns.contains { fileName.range(of: $0, options: .regularExpression) != nil }
    }
}

/// Identifies the contents of a guest app bundle.
enum GuestAppBundleDigest {
    /// Computes a digest that changes whenever anything in the bundle does, be it code or resources.
    ///
    /// Every file contributes its path and contents, and every symbolic link its path and destination,
    /// in an order that doesn't depend on how the file system lists them.
    static func compute(for bundleURL: URL) throws -> String {
        let fileManager = FileManager.default
        let root = bundleURL.resolvingSymlinksInPath()

        var hash = SHA256()

        for path in try fileManager.subpathsOfDirectory(atPath: root.path).sorted() {
            let url = root.appendingPathComponent(path)
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            let type = attributes[.type] as? FileAttributeType

            switch type {
            case .typeRegular:
                // An executable and a resource with the same bytes aren't interchangeable.
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                hash.update(data: Data([permissions & 0o111 == 0 ? 0 : 1]))
                hash.update(entry: path, contents: try Data(contentsOf: url, options: .mappedIfSafe))
            case .typeSymbolicLink:
                hash.update(data: Data([2]))
                hash.update(entry: path, contents: Data(try fileManager.destinationOfSymbolicLink(atPath: url.path).utf8))
            default:
                continue
            }
        }

        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private extension SHA256 {
    /// Lengths are included so that the boundary between a path and its contents can't be moved without changing the digest.
    mutating func update(entry path: String, contents: Data) {
        let name = Data(path.utf8)

        for length in [UInt64(name.count), UInt64(contents.count)] {
            withUnsafeBytes(of: length.littleEndian) { update(bufferPointer: $0) }
        }

        update(data: name)
        update(data: contents)
    }
}
