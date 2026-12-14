import Foundation
import OSLog

/// Finds the base images that are stored in a library.
public struct VBBaseImageStore: Sendable {
    public let libraryURL: URL

    private let logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "VBBaseImageStore")

    public init(libraryURL: URL) {
        self.libraryURL = libraryURL
    }

    /// The store for the library that's currently in use.
    public static var current: VBBaseImageStore { VBBaseImageStore(libraryURL: VBSettings.current.libraryURL) }

    /// The base images in the library, sorted by name. A bundle that can't be read is left out.
    public func baseImages() -> [VBBaseImage] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: libraryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []

        return contents
            .filter { $0.pathExtension == VBBaseImage.bundleExtension }
            .compactMap { url in
                do {
                    return try VBBaseImage(bundleURL: url)
                } catch {
                    logger.error("Unable to read base image at \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Finds the base image that a linked disk image refers to.
    ///
    /// The library is looked at first, so that a base image that was renamed is still found. A base image that's not in the library
    /// is expected to be where it was when the link was made, which is how virtual machines stored outside of the library find theirs.
    public func resolve(_ reference: VBBaseImageReference) throws -> VBBaseImage {
        if let baseImage = baseImages().first(where: { $0.id == reference.id }) {
            return baseImage
        }

        if let url = reference.lastKnownURL,
           let baseImage = try? VBBaseImage(bundleURL: url),
           baseImage.id == reference.id
        {
            return baseImage
        }

        throw BaseImageError.baseImageNotFound(reference.name)
    }

    /// Where a new base image with the given name goes.
    func bundleURL(forBaseImageNamed name: String) -> URL {
        libraryURL
            .appendingPathComponent(name)
            .appendingPathExtension(VBBaseImage.bundleExtension)
    }
}
