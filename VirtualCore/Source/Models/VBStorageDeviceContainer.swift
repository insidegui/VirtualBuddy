import Foundation

/// Adopted by ``VBVirtualMachine`` in order to help resolve storage devices when bootstrapping a VM.
public protocol VBStorageDeviceContainer {
    var bundleURL: URL { get }
    var storageDevices: [VBStorageDevice] { get }
    var bootDevice: VBStorageDevice { get throws }
    var bootDiskImage: VBManagedDiskImage { get throws }
    var allowDiskImageCreation: Bool { get }
    func diskImageURL(for image: VBManagedDiskImage) -> URL
    func diskImageURL(for device: VBStorageDevice) -> URL
}

// MARK: - Default Implementations

/// These default implementations take care of resolving disk images.
public extension VBStorageDeviceContainer {
    var allowDiskImageCreation: Bool { false }

    var bootDevice: VBStorageDevice {
        get throws {
            guard let device = storageDevices.first(where: { $0.isBootVolume }) else {
                throw Failure("The virtual machine lacks a bootable storage device.")
            }

            return device
        }
    }

    var bootDiskImage: VBManagedDiskImage {
        get throws {
            let device = try bootDevice

            switch device.backing {
            case .managedImage(let image):
                return image
            case .linkedImage(let linked):
                return linked.overlay
            case .customImage:
                throw Failure("The boot device must use a disk image managed by VirtualBuddy")
            }
        }
    }

    func diskImageURL(for image: VBManagedDiskImage) -> URL {
        bundleURL
            .appendingPathComponent(image.filename)
            .appendingPathExtension(image.format.fileExtension)
    }

    func diskImageURL(for device: VBStorageDevice) -> URL {
        switch device.backing {
        case .managedImage(let image):
            return diskImageURL(for: image)
        case .customImage(let customURL):
            return customURL
        case .linkedImage(let linked):
            /// The overlay is the part of the disk that belongs to the virtual machine, the base image is resolved separately.
            return diskImageURL(for: linked.overlay)
        }
    }
}
