import Foundation
import UniformTypeIdentifiers

/// A sealed disk image that any number of virtual machines can be linked to, along with what a virtual machine needs in order to start up from it.
///
/// A base image is created from a virtual machine and never changes afterwards. Each virtual machine linked to it
/// keeps what it writes in its own overlay, so the base image is shared instead of copied.
public struct VBBaseImage: Identifiable, Hashable, Sendable {

    /// **Stored in the base image's bundle, so the note at the top of ConfigurationModels.swift applies to this as well.**
    public struct Metadata: Hashable, Codable, Sendable {
        public static let currentVersion = 1

        public var version = Self.currentVersion
        public var uuid: UUID
        public var creationDate: Date
        /// The name of the virtual machine that the base image was created from.
        public var sourceName: String
        public var systemType: VBGuestType
        /// The version of the operating system that the virtual machine last reported before the base image was created from it.
        public var guestSystemVersion: String?
        public var guestSystemBuild: String?
        public var disk: Disk
    }

    /// Describes the sealed disk image of a base image.
    public struct Disk: Hashable, Codable, Sendable {
        /// The name of the disk image file in the bundle.
        public var fileName: String
        public var format: VBManagedDiskImage.Format
        /// The capacity of the disk in bytes, which every overlay inherits.
        public var size: UInt64
    }

    public internal(set) var bundleURL: URL
    public internal(set) var metadata: Metadata

    public var id: UUID { metadata.uuid }
    public var name: String { bundleURL.deletingPathExtension().lastPathComponent }

    /// The reference that the storage device of a virtual machine uses to link to this base image.
    public var reference: VBBaseImageReference {
        VBBaseImageReference(id: id, name: name, lastKnownURL: bundleURL)
    }
}

// MARK: - Bundle Layout

public extension VBBaseImage {
    static let bundleExtension = "vbbase"

    /// Whether the host can run virtual machines that are linked to a base image.
    static var isSupportedByHost: Bool {
        if #available(macOS 27.0, *) { true } else { false }
    }

    var thumbnailURL: URL { metadataDirectoryURL.appendingPathComponent(VBVirtualMachine.thumbnailFileName) }

    /// The space that the base image takes up on disk, which is shared by every virtual machine linked to it.
    var allocatedByteCount: UInt64? { diskImageURL.allocatedByteCount }
}

extension VBBaseImage {
    static let hardwareModelFileName = "HardwareModel"
    static let auxiliaryStorageFileName = "AuxiliaryStorage"

    var diskImageURL: URL { bundleURL.appendingPathComponent(metadata.disk.fileName) }
    var hardwareModelURL: URL { bundleURL.appendingPathComponent(Self.hardwareModelFileName) }
    var auxiliaryStorageURL: URL { bundleURL.appendingPathComponent(Self.auxiliaryStorageFileName) }
    var metadataDirectoryURL: URL { Self.metadataDirectoryURL(in: bundleURL) }

    static func metadataDirectoryURL(in bundleURL: URL) -> URL {
        bundleURL.appendingPathComponent(VBVirtualMachine.metadataDirectoryName)
    }

    static func metadataURL(in bundleURL: URL) -> URL {
        metadataDirectoryURL(in: bundleURL).appendingPathComponent(VBVirtualMachine.metadataFilename)
    }

    static func configurationURL(in bundleURL: URL) -> URL {
        metadataDirectoryURL(in: bundleURL).appendingPathComponent(VBVirtualMachine.configurationFilename)
    }
}

// MARK: - Reading

public extension VBBaseImage {
    /// Reads the base image in the bundle.
    init(bundleURL: URL) throws {
        let data = try Data(contentsOf: Self.metadataURL(in: bundleURL))
        let metadata = try PropertyListDecoder.virtualBuddy.decode(Metadata.self, from: data)

        guard metadata.version <= Metadata.currentVersion else {
            throw BaseImageError.createdByNewerVersion(bundleURL.deletingPathExtension().lastPathComponent)
        }

        self.init(bundleURL: bundleURL, metadata: metadata)
    }

    /// The configuration of the virtual machine that the base image was created from, which new virtual machines start out with.
    func loadConfigurationTemplate() throws -> VBMacConfiguration {
        let data = try Data(contentsOf: Self.configurationURL(in: bundleURL))
        return try PropertyListDecoder.virtualBuddy.decode(VBMacConfiguration.self, from: data)
    }

    /// Makes sure the sealed disk image is where it should be and is still the one that the base image was created with.
    ///
    /// An ASIF disk image identifies its own contents, which is checked when an overlay is stacked on top of it.
    /// A raw disk image has nothing of the sort, so all that can be told is whether it's still the same size.
    func verifyDiskImage() throws {
        var info = stat()
        guard lstat(diskImageURL.path, &info) == 0 else {
            throw BaseImageError.diskImageMissing(name)
        }

        if metadata.disk.format == .raw, UInt64(info.st_size) != metadata.disk.size {
            throw BaseImageError.baseImageChanged(name)
        }
    }
}

extension URL {
    /// The space that the file takes up on disk, which for a sparse file or a clone is less than its size.
    var allocatedByteCount: UInt64? {
        guard let values = try? resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]) else { return nil }
        return (values.totalFileAllocatedSize ?? values.fileAllocatedSize).map(UInt64.init)
    }
}

public extension UTType {
    static let virtualBuddyBaseImage = UTType(exportedAs: "codes.rambo.VirtualBuddy.BaseImage", conformingTo: .bundle)
}
