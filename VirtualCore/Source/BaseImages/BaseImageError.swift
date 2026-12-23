import Foundation

public enum BaseImageError: LocalizedError, Equatable {
    /// Disk images linked to a base image need DiskImageKit, which the host doesn't have.
    case requiresNewerSystem
    case baseImageNotFound(String)
    case diskImageMissing(String)
    /// The base image is not the one that the virtual machine's overlay was created on.
    case baseImageChanged(String)
    case createdByNewerVersion(String)
    case overlayMissing
    case notEligible(String)
    case nameInUse(String)
    case inUse(name: String, virtualMachines: [String])
    case notLinked(String)

    public var errorDescription: String? {
        switch self {
        case .requiresNewerSystem:
            "To use a base image, your Mac needs macOS 27 or later."
        case .baseImageNotFound(let name):
            "Return the missing base image “\(name)” to the library to use this virtual machine."
        case .diskImageMissing(let name):
            "The base image “\(name)” is missing its disk image."
        case .baseImageChanged(let name):
            "The boot disk no longer matches “\(name)”. Resetting to that base image lets you use this virtual machine again, but deletes its boot disk changes."
        case .createdByNewerVersion(let name):
            "The base image “\(name)” was created by a newer version of VirtualBuddy."
        case .overlayMissing:
            "This virtual machine’s disk image is missing."
        case .notEligible(let reason):
            reason
        case .nameInUse(let name):
            "A base image named “\(name)” already exists. Choose another name."
        case .inUse(let name, let virtualMachines):
            "The base image “\(name)” can’t be removed because it’s used by \(ListFormatter.localizedString(byJoining: virtualMachines.map { "“\($0)”" }))."
        case .notLinked(let name):
            "“\(name)” was not created from a base image."
        }
    }
}
