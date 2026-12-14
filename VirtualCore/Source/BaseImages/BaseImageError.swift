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
            "Virtual machines created from a base image require macOS 27 or later."
        case .baseImageNotFound(let name):
            "The base image “\(name)” that this virtual machine was created from can’t be found. Put it back in the library to use this virtual machine."
        case .diskImageMissing(let name):
            "The base image “\(name)” is missing its disk image."
        case .baseImageChanged(let name):
            "The disk of this virtual machine no longer matches the base image “\(name)”. Reset the virtual machine to its base image to use it again."
        case .createdByNewerVersion(let name):
            "The base image “\(name)” was created by a newer version of VirtualBuddy."
        case .overlayMissing:
            "The disk image of this virtual machine does not exist."
        case .notEligible(let reason):
            reason
        case .nameInUse(let name):
            "There’s already a base image named “\(name)”. Please choose a different name."
        case .inUse(let name, let virtualMachines):
            "The base image “\(name)” can’t be removed because it’s used by \(ListFormatter.localizedString(byJoining: virtualMachines.map { "“\($0)”" }))."
        case .notLinked(let name):
            "“\(name)” was not created from a base image."
        }
    }
}
