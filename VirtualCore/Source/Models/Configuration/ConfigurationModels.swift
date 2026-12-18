//
//  ConfigurationModels.swift
//  VirtualCore
//
//  Created by Guilherme Rambo on 17/07/22.
//

import Foundation
import SystemConfiguration

/**
 ## Note to contributors:

 Care must be taken when changing any of the structs in this file that conform to `Codable`,
 since users may have VMs configured using older versions of the structs. Failure to decode the configuration
 after updates to how it's stored can result in data loss.

 In order to keep backwards-compatibility for new properties without having to make everything optional,
 the `@DecodableDefault` property wrapper can be used.
 */

public enum VBGuestType: String, Identifiable, Codable, CaseIterable, ProvidesEmptyPlaceholder, Sendable {
    public var id: RawValue { rawValue }
    
    case mac
    case linux

    public static var empty: VBGuestType { .mac }
}

public struct VBMacConfiguration: Hashable, Codable {
    
    public enum SupportState: Hashable {
        case supported
        case warnings([String])
        case unsupported([String])
    }

    @DecodableDefault.EmptyPlaceholder public var provisioningUUID = UUID()

    public static let currentVersion = 0
    @DecodableDefault.Zero public var version = VBMacConfiguration.currentVersion

    @DecodableDefault.FirstCase
    public var systemType: VBGuestType = .mac

    public var hardware = VBMacDevice.default
    public var sharedFolders = [VBSharedFolder]()
    @DecodableDefault.True
    public var guestAdditionsEnabled = true

    @DecodableDefault.False
    public var rosettaSharingEnabled = false

    @DecodableDefault.True
    public var clipboardSharingEnabled = true

    @DecodableDefault.False
    public var automaticallySyncGuestAppearance = false

    @DecodableDefault.True public var captureSystemKeys = true

    @DecodableDefault.False public var provisioningEnabled = false
    public var provisioning: VBMacProvisioningConfiguration? = nil

    public var hasSharedFolders: Bool { !sharedFolders.filter(\.isEnabled).isEmpty }

    /// Manual override for which guest app version should be mounted for this virtual machine.
    ///
    /// `nil` means use the copy of VirtualBuddyGuest that's embedded in the current build of VirtualBuddy.
    public var guestAppVersion: CatalogLegacyGuestAppVersion.ID? = nil

    /// The macOS clipboard service doesn't affect device topology. Keep the
    /// stricter choice across save and restore, without editing either source.
    /// Linux must reconstruct the exact SPICE devices from the saved session.
    func forRun(restoring saved: Self?, isolateClipboard: Bool) -> Self {
        var result = saved ?? self
        if result.systemType == .mac, isolateClipboard || !clipboardSharingEnabled {
            result.clipboardSharingEnabled = false
        }
        return result
    }

}

// MARK: - Hardware Configuration

/// Configures a disk image that's managed by VirtualBuddy, as opposed to a disk image that the user provides.
/// **Read the note at the top of this file before modifying this**
public struct VBManagedDiskImage: Identifiable, Hashable, Codable {
    public init(id: String = UUID().uuidString, filename: String, size: UInt64, format: VBManagedDiskImage.Format = .sparse) {
        self.id = id
        self.filename = filename
        self.size = size
        self.format = format
    }
    
    public static let defaultBootDiskImageSize: UInt64 = 64 * .storageGigabyte
    public static let minimumBootDiskImageSize: UInt64 = 2 * .storageGigabyte
    public static let maximumBootDiskImageSize: UInt64 = 8 * .storageTerabyte

    public static let minimumExtraDiskImageSize: UInt64 = 1 * .storageGigabyte
    public static let maximumExtraDiskImageSize: UInt64 = 512 * .storageGigabyte
    
    public enum Format: Int, Codable, Sendable {
        case raw
        case dmg
        case sparse
        case asif

        /// The default format for the boot disk image in the current environment.
        static var defaultBootDisk: Format {
            if #available(macOS 26, *), VBSettings.current.bootDiskImagesUseASIF {
                .asif
            } else {
                .raw
            }
        }

        var fileExtension: String {
            switch self {
            case .raw: "img"
            case .dmg: "dmg"
            case .sparse: "sparseimage"
            case .asif: "asif"
            }
        }

        public var isSupported: Bool {
            switch self {
            case .raw, .dmg, .sparse:
                true
            case .asif:
                if #available(macOS 26, *) {
                    true
                } else {
                    false
                }
            }
        }

        public var displayName: String {
            switch self {
            case .raw: "Raw Image"
            case .dmg: "Disk Image (DMG)"
            case .sparse: "Sparse Image"
            case .asif: "Apple Sparse Image Format (ASIF)"
            }
        }
    }
    
    public var id: String = UUID().uuidString
    public var filename: String
    public var size: UInt64
    public var format: Format = .sparse
    @DecodableDefault.False
    public var resizePending = false

    // Not a stored property because Format.defaultBootDisk can change based on user preferences.
    public static var managedBootImage: VBManagedDiskImage {
        VBManagedDiskImage(
            id: "__BOOT__",
            filename: "Disk",
            size: Self.defaultBootDiskImageSize,
            format: .defaultBootDisk
        )
    }
    
    public static var template: VBManagedDiskImage {
        VBManagedDiskImage(
            filename: RandomNameGenerator.shared.newName(),
            size: VBManagedDiskImage.minimumExtraDiskImageSize,
            format: .raw
        )
    }

    public var canBeResized: Bool {
        switch format {
        case .raw, .sparse: true
        case .dmg, .asif: false
        }
    }
}

/// Identifies the base image that a linked disk image depends on.
/// **Read the note at the top of this file before modifying this**
public struct VBBaseImageReference: Hashable, Codable, Sendable {
    public init(id: UUID, name: String, lastKnownURL: URL? = nil) {
        self.id = id
        self.name = name
        self.lastKnownURL = lastKnownURL
    }

    /// The identifier of the base image, which stays the same when the base image is renamed or moved.
    public var id: UUID
    /// The name the base image had when the link was made, used to describe the base image when it can't be found.
    public var name: String
    /// Where the base image was when the link was made, used to find base images that are stored outside of the library.
    public var lastKnownURL: URL?
}

/// Configures a disk image made of a layer in the virtual machine's bundle on top of a base image shared with other virtual machines.
/// **Read the note at the top of this file before modifying this**
public struct VBLinkedDiskImage: Hashable, Codable {
    public init(overlay: VBManagedDiskImage, base: VBBaseImageReference) {
        self.overlay = overlay
        self.base = base
    }

    /// The layer that stores everything the virtual machine writes. It's the only part of the disk that belongs to the virtual machine.
    public var overlay: VBManagedDiskImage
    /// The base image underneath the overlay, which is never written to.
    public var base: VBBaseImageReference

    /// The overlay for the boot disk of a virtual machine created from a base image.
    public static func bootImage(base: VBBaseImageReference, size: UInt64) -> VBLinkedDiskImage {
        var overlay = VBManagedDiskImage.managedBootImage
        overlay.size = size
        overlay.format = .asif

        return VBLinkedDiskImage(overlay: overlay, base: base)
    }
}

/// Configures a storage device.
/// **Read the note at the top of this file before modifying this**
public struct VBStorageDevice: Identifiable, Hashable, Codable {
    public init(id: String = UUID().uuidString, isBootVolume: Bool, isEnabled: Bool = true, isReadOnly: Bool, isUSBMassStorageDevice: Bool, backing: VBStorageDevice.BackingStore) {
        self.id = id
        self.isBootVolume = isBootVolume
        self.isEnabled = isEnabled
        self.isReadOnly = isReadOnly
        self.isUSBMassStorageDevice = isUSBMassStorageDevice
        self.backing = backing
    }
    
    /// The underlying storage for the device, which can be a disk image managed by VirtualBuddy,
    /// a custom disk image, or a disk image linked to a base image.
    public enum BackingStore: Hashable, Codable {
        /// Image created and managed by VirtualBuddy.
        case managedImage(VBManagedDiskImage)
        /// Arbitrary image provided by the user, file must exist on disk at the same location
        /// if the image is to be used again in the future.
        case customImage(URL)
        /// Overlay created and managed by VirtualBuddy on top of a base image that's shared with other virtual machines.
        ///
        /// Versions of VirtualBuddy that don't know this case fail to decode the configuration and don't list the virtual machine.
        /// That's on purpose: the overlay on its own is not a usable disk, so it must never be mistaken for a managed image.
        case linkedImage(VBLinkedDiskImage)
    }
    
    public var id: String = UUID().uuidString
    /// `true` for the initial boot volume (Disk.img) that's created by VirtualBuddy.
    public internal(set) var isBootVolume: Bool
    /// Setting to `false` disables the storage device without removing it from the VM.
    @DecodableDefault.True
    public var isEnabled: Bool
    /// `true` if this storage device represents a clone created for a virtual machine save state.
    @DecodableDefault.False
    public var isSavedStateClone: Bool
    /// `true` when the device can't be written to by the VM.
    public var isReadOnly: Bool
    /// `true` when the device represents an external USB mass storage device in the guest OS.
    public var isUSBMassStorageDevice: Bool
    /// The underlying storage for the storage device, which can currently be a disk image managed
    /// by VirtualBuddy, or a custom image provided by the user.
    public var backing: BackingStore
    
    public static var defaultBootDevice: VBStorageDevice {
        VBStorageDevice(
            isBootVolume: true,
            isReadOnly: false,
            isUSBMassStorageDevice: false,
            backing: .managedImage(.managedBootImage)
        )
    }

    public static var template: VBStorageDevice {
        let name = RandomNameGenerator.shared.newName()
        
        let image = VBManagedDiskImage(
            filename: name,
            size: VBManagedDiskImage.minimumExtraDiskImageSize,
            format: .sparse
        )
        
        return VBStorageDevice(
            isBootVolume: false,
            isReadOnly: false,
            isUSBMassStorageDevice: false,
            backing: .managedImage(image)
        )
    }
    
    public var canBeResized: Bool {
        guard case .managedImage(let image) = backing else { return false }
        return image.canBeResized
    }

    public var displayName: String {
        guard !isBootVolume else { return "Boot" }

        switch backing {
        case .customImage(let url):
            return url.deletingPathExtension().lastPathComponent
        case .managedImage(let image):
            return image.filename
        case .linkedImage(let linked):
            return linked.overlay.filename
        }
    }

    /// The linked disk image that backs this device, if it's linked to a base image.
    public var linkedImage: VBLinkedDiskImage? {
        guard case .linkedImage(let linked) = backing else { return nil }
        return linked
    }
}

public extension VBMacConfiguration {
    /// The base images that the storage devices of the virtual machine are linked to.
    var baseImageReferences: [VBBaseImageReference] {
        hardware.storageDevices.compactMap { $0.linkedImage?.base }
    }
}

/// Configures a display device.
/// **Read the note at the top of this file before modifying this**
public struct VBDisplayDevice: Identifiable, Hashable, Codable, Sendable {
    public init(id: UUID = UUID(), name: String = "Default", width: Int = 1920, height: Int = 1080, pixelsPerInch: Int = 144, automaticallyReconfiguresDisplay: Bool = false) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.pixelsPerInch = pixelsPerInch
        self.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
    }
    
    public var id = UUID()
    public var name = "Default"
    public var width = 1920
    public var height = 1080
    public var pixelsPerInch = 144
    @DecodableDefault.False public var automaticallyReconfiguresDisplay = false
}

/// Configures a network device.
/// **Read the note at the top of this file before modifying this**
public struct VBNetworkDevice: Identifiable, Hashable, Codable {
    public static let defaultID = "Default"
    public static let automaticBridgeID = "Automatic Bridge"

    public init(id: String = VBNetworkDevice.defaultID, name: String = "Default", kind: VBNetworkDevice.Kind = Kind.NAT, macAddress: String = VZMACAddress.randomLocallyAdministered().string.uppercased()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.macAddress = macAddress
    }
    
    public enum Kind: Int, Identifiable, CaseIterable, Codable {
        public var id: RawValue { rawValue }

        case NAT
        case bridge
        
        public var name: String {
            switch self {
            case .NAT: return "NAT"
            case .bridge: return "Bridge"
            }
        }
    }

    public var id = VBNetworkDevice.defaultID
    public var name = "Default"
    public var kind = Kind.NAT
    public var macAddress = VZMACAddress.randomLocallyAdministered().string.uppercased()
}

/// Configures a pointing device, such as a mouse or trackpad.
/// **Read the note at the top of this file before modifying this**
public struct VBPointingDevice: Hashable, Codable {
    public enum Kind: Int, Identifiable, CaseIterable, Codable {
        public var id: RawValue { rawValue }

        case mouse
        case trackpad
        
        public var name: String {
            switch self {
            case .mouse: return "Mouse"
            case .trackpad: return "Trackpad"
            }
        }
    }

    public var kind = Kind.mouse
}

/// Configures a keyboard device.
/// **Read the note at the top of this file before modifying this**
public struct VBKeyboardDevice: Hashable, Codable, ProvidesEmptyPlaceholder {
    public enum Kind: Int, Identifiable, CaseIterable, Codable {
        public var id: RawValue { rawValue }

        case generic
        case mac

        public var name: String {
            switch self {
            case .generic: return "Generic"
            case .mac: return "Mac"
            }
        }
    }

    public var kind = Kind.generic

    public static var empty: VBKeyboardDevice { VBKeyboardDevice(kind: .generic) }
}

/// Configures sound input/output.
/// **Read the note at the top of this file before modifying this**
public struct VBSoundDevice: Identifiable, Hashable, Codable {
    public var id = UUID()
    public var name = "Default"
    public var enableOutput = true
    public var enableInput = true
}

/// Identifies a host USB device that may be attached to a virtual machine.
/// **Read the note at the top of this file before modifying this**
public struct VBUSBDevice: Identifiable, Hashable, Codable, Sendable {
    public struct ID: Hashable, Codable, Sendable {
        public let vendorID: UInt16
        public let productID: UInt16

        public init(vendorID: UInt16, productID: UInt16) {
            self.vendorID = vendorID
            self.productID = productID
        }
    }

    public let vendorID: UInt16
    public let productID: UInt16
    public var name: String?

    public var id: ID { ID(vendorID: vendorID, productID: productID) }

    public init(vendorID: UInt16, productID: UInt16, name: String? = nil) {
        self.vendorID = vendorID
        self.productID = productID
        self.name = name
    }
}

public extension VBUSBDevice {
    static func parseIdentifier(_ input: String) -> UInt16? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let radix: Int
        let digits: Substring

        if value.hasPrefix("0x") || value.hasPrefix("0X") {
            radix = 16
            digits = value.dropFirst(2)
        } else if value.contains(where: { $0.isHexDigit && !$0.isNumber }) {
            radix = 16
            digits = value[...]
        } else {
            radix = 10
            digits = value[...]
        }

        guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt16(digits, radix: radix)
    }
}

/// Describes a Mac VM with its associated hardware configuration.
/// **Read the note at the top of this file before modifying this**
public struct VBMacDevice: Hashable, Codable {
    public init(cpuCount: Int, memorySize: UInt64, pointingDevice: VBPointingDevice, keyboardDevice: VBKeyboardDevice, displayDevices: [VBDisplayDevice], networkDevices: [VBNetworkDevice], soundDevices: [VBSoundDevice], storageDevices: [VBStorageDevice], usbDevices: [VBUSBDevice] = [], NVRAM: [VBNVRAMVariable] = [VBNVRAMVariable]()) {
        self.cpuCount = cpuCount
        self.memorySize = memorySize
        self.pointingDevice = pointingDevice
        self.keyboardDevice = keyboardDevice
        self.displayDevices = displayDevices
        self.networkDevices = networkDevices
        self.soundDevices = soundDevices
        self.storageDevices = storageDevices
        self.usbDevices = usbDevices
        self.NVRAM = NVRAM
    }
    
    public var cpuCount: Int
    public var memorySize: UInt64
    public var pointingDevice: VBPointingDevice
    @DecodableDefault.EmptyPlaceholder
    public var keyboardDevice: VBKeyboardDevice
    public var displayDevices: [VBDisplayDevice]
    public var networkDevices: [VBNetworkDevice]
    public var soundDevices: [VBSoundDevice]
    @DecodableDefault.EmptyList
    public var usbDevices: [VBUSBDevice]
    public var NVRAM = [VBNVRAMVariable]()
    
    public var storageDevices: [VBStorageDevice] {
        /// Special handling for migration from previous versions.
        /// Ensures all VMs have the boot storage device set if no storage devices are
        /// present in the loaded configuration.
        get { _storageDevices ?? [.defaultBootDevice] }
        set { _storageDevices = newValue }
    }
    private var _storageDevices: [VBStorageDevice]? = nil
    
    mutating func addMissingBootDeviceIfNeeded() {
        guard _storageDevices == nil else { return }
        _storageDevices = [.defaultBootDevice]
    }
}

// MARK: - Provisioning

public struct VBMacProvisioningConfiguration: Hashable, Codable, Sendable {
    public static let keychainItemService = "codes.rambo.VirtualBuddy.Provisioning"
    
    public var enablesRemoteLogin: Bool
    public var logsInAutomatically: Bool
    public var fullName: String
    public var username: String
    @KeychainReference public var password: String

    public init(enablesRemoteLogin: Bool = false, logsInAutomatically: Bool = false, fullName: String = "", username: String = "", password: KeychainReference) {
        self.enablesRemoteLogin = enablesRemoteLogin
        self.logsInAutomatically = logsInAutomatically
        self.fullName = fullName
        self.username = username
        self._password = password
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(enablesRemoteLogin)
        hasher.combine(logsInAutomatically)
        hasher.combine(fullName)
        hasher.combine(username)
    }

    public static func ==(lhs: VBMacProvisioningConfiguration, rhs: VBMacProvisioningConfiguration) -> Bool {
        lhs.enablesRemoteLogin == rhs.enablesRemoteLogin
        && lhs.logsInAutomatically == rhs.logsInAutomatically
        && lhs.fullName == rhs.fullName
        && lhs.username == rhs.username
    }
}

public extension VBMacProvisioningConfiguration {
    enum FormField: CaseIterable, Sendable {
        case global
        case fullName
        case username
        case password
        case passwordConfirmation
    }

    struct FormData: Hashable, Sendable {
        public var fullName: String
        public var username: String
        public var password: String
        public var passwordConfirmation: String

        public init(fullName: String = "", username: String = "", password: String = "", passwordConfirmation: String = "") {
            self.fullName = fullName
            self.username = username
            self.password = password
            self.passwordConfirmation = passwordConfirmation
        }
    }
}

public extension VBMacProvisioningConfiguration.FormData {
    static let minPasswordLength = 4

    func validationErrorMessage(for field: VBMacProvisioningConfiguration.FormField, value: String? = nil) -> String? {
        switch field {
        case .global: nil
        case .fullName: (value ?? fullName).isEmpty ? "Can’t be empty" : nil
        case .username: (value ?? username).isEmpty ? "Can’t be empty" : nil
        case .password: if (value ?? password).count < Self.minPasswordLength {
            "Must be 4 characters or longer"
        } else {
            nil
        }
        case .passwordConfirmation: if !password.isEmpty {
            if (value ?? passwordConfirmation) != password {
                "Passwords don’t match"
            } else {
                nil
            }
        } else {
            nil
        }
        }
    }

    func validationErrorMessages() -> [VBMacProvisioningConfiguration.FormField: String] {
        var result = [VBMacProvisioningConfiguration.FormField: String]()

        for field in VBMacProvisioningConfiguration.FormField.allCases {
            result[field] = validationErrorMessage(for: field)
        }

        return result
    }

    init(_ configuration: VBMacProvisioningConfiguration) {
        self.init(
            fullName: configuration.fullName,
            username: configuration.username,
            password: configuration.password,
            passwordConfirmation: configuration.password
        )
    }
}

public extension VBMacConfiguration {
    struct ProvisioningSetupError: Error {
        public let validationErrorMessages: [VBMacProvisioningConfiguration.FormField: String]

        fileprivate init(validationErrorMessages: [VBMacProvisioningConfiguration.FormField : String]) {
            self.validationErrorMessages = validationErrorMessages
        }
    }

    /// Validates the provisioning form data, creates the corresponding ``VBMacProvisioningConfiguration`` and associates it with the virtual machine.
    mutating func applyProvisioningConfiguration(with data: VBMacProvisioningConfiguration.FormData) throws {
        let validationErrors = data.validationErrorMessages()

        guard validationErrors.isEmpty else {
            throw ProvisioningSetupError(validationErrorMessages: validationErrors)
        }

        /// Usernames with leading or trailing whitespace are rejected by Virtualization (https://github.com/insidegui/VirtualBuddy/discussions/686#discussioncomment-17278047)
        /// It does not seem to reject full names or passwords with leading/trailing whitespaces, but I'm also trimming full name for consistency.
        let sanitizedFullName = data.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitizedUsername = data.username.trimmingCharacters(in: .whitespacesAndNewlines)

        let configuration = VBMacProvisioningConfiguration(
            fullName: sanitizedFullName,
            username: sanitizedUsername,
            password: KeychainReference(
                service: VBMacProvisioningConfiguration.keychainItemService,
                account: provisioningUUID.uuidString
            )
        )

        try configuration.$password.write(data.password)

        try configuration.validateWithVirtualization()

        self.provisioning = configuration
    }

    var provisioningSetup: Bool { provisioning != nil }
}

// MARK: - Sharing And Other Features

/// Configures a folder that's shared between the host and the guest.
/// **Read the note at the top of this file before modifying this**
public struct VBSharedFolder: Identifiable, Hashable, Codable {
    /// The name the VirtualBuddy share will have in the guest OS.
    ///
    /// This is the name that must be used with the `mount` command, like so:
    /// ```
    /// mkdir -p ~/Desktop/VirtualBuddyShared && mount -t virtiofs VirtualBuddyShared ~/Desktop/VirtualBuddyShared
    /// ```
    public static let virtualBuddyShareName = "VirtualBuddyShared"

    public static let rosettaShareName = "Rosetta"

    public init(id: UUID = UUID(), url: URL, isEnabled: Bool = true, isReadOnly: Bool = false, customMountPointName: String? = nil) {
        self.id = id
        self.url = url
        self.isEnabled = isEnabled
        self.isReadOnly = isReadOnly
        self.customMountPointName = customMountPointName
    }

    public var id = UUID()
    public var name: String { url.lastPathComponent }
    public var url: URL
    @DecodableDefault.True
    public var isEnabled = true
    public var isReadOnly = false
    
    /// A custom name for the folder when mounted in the guest OS.
    public var customMountPointName: String? = nil
    /// The default name for the folder when mounted in the guest OS
    var mountPointName: String { url.lastPathComponent }
    /// The effective name this folder will have when mounted in the guest OS.
    public var effectiveMountPointName: String { customMountPointName ?? mountPointName }
}

public extension VBMacConfiguration {
    func hasSharedFolder(with url: URL) -> Bool {
        sharedFolders.contains(where: { $0.url.path == url.path })
    }

    @discardableResult
    mutating func addSharedFolder(with url: URL) throws -> VBSharedFolder {
        guard !VirtualBuddyManagedPreferences.sharedFoldersDisabled else {
            VirtualBuddyManagedPreferences.logger.notice("Adding a shared folder denied by DisableSharedFolders")
            throw Failure("Shared folders are disabled by your organization.")
        }

        guard url.isReadableDirectory else {
            throw Failure("VirtualBuddy couldn't access the selected location, or it is not a directory.")
        }

        guard !hasSharedFolder(with: url) else {
            throw Failure("That directory is already in the shared folders.")
        }

        /// Figure out how many "Folder", "Folder 1", "Folder 2", and so on we have in the shared folders collection.
        let conflictingMountPointCount = sharedFolders.filter { $0.mountPointName.trimmingCharacters(in: .decimalDigits.union(.whitespacesAndNewlines)).hasPrefix(url.lastPathComponent) }.count
        
        let customMountPointName: String?
        if conflictingMountPointCount > 0 {
            customMountPointName = "\(url.lastPathComponent) \(conflictingMountPointCount + 1)"
        } else {
            customMountPointName = nil
        }
        
        let folder = VBSharedFolder(url: url, customMountPointName: customMountPointName)

        sharedFolders.append(folder)

        return folder
    }

    mutating func removeSharedFolders(with identifiers: Set<VBSharedFolder.ID>) {
        sharedFolders.removeAll(where: { identifiers.contains($0.id) })
    }
    
    func hasSharedFolders(inVolume volumeURL: URL) -> Bool {
        sharedFolders.contains(where: { $0.externalVolumeURL == volumeURL })
    }
}

public extension VBSharedFolder {
    var shortName: String {
        if url.path.hasPrefix(NSHomeDirectory()) {
            return url.lastPathComponent
        } else {
            return url.path
        }
    }

    var shortNameForDialogs: String { url.lastPathComponent }

    var externalVolumeURL: URL? { url.externalVolumeURL }

    var errorMessage: String? {
        guard !url.isReadableDirectory else { return nil }
        if let externalVolumeURL, !externalVolumeURL.isReadableDirectory {
            return "This directory is in a removable volume that's not currently available."
        } else {
            return "This directory doesn't exist, or VirtualBuddy can't read it right now."
        }
    }

    var isAvailable: Bool { url.isReadableDirectory }
}

public extension URL {
    var isReadableDirectory: Bool {
        var isDir = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return true
    }
}



// MARK: - Default Devices

public extension VBMacConfiguration {
    static var `default`: VBMacConfiguration { .init() }

    func guestType(_ type: VBGuestType) -> Self {
        var mSelf = self
        mSelf.systemType = type
        return mSelf
    }
}

public extension VBMacDevice {
    static var `default`: VBMacDevice {
        VBMacDevice(
            cpuCount: .vb_suggestedVirtualCPUCount,
            memorySize: .vb_suggestedMemorySize,
            pointingDevice: .default,
            keyboardDevice: .default,
            displayDevices: [.default],
            networkDevices: [.default],
            soundDevices: [.default],
            storageDevices: [.defaultBootDevice]
        )
    }
}

public extension VBPointingDevice {
    static var `default`: VBPointingDevice { .init() }

    static let mouse = VBPointingDevice(kind: .mouse)
    static let trackpad = VBPointingDevice(kind: .mouse)
}

public extension VBKeyboardDevice {
    static var `default`: VBKeyboardDevice { .empty }

    static let generic = VBKeyboardDevice(kind: .generic)
    static let mac = VBKeyboardDevice(kind: .mac)
}

public extension VBNetworkDevice {
    static var `default`: VBNetworkDevice { .init() }
}

public extension VBSoundDevice {
    static var `default`: VBSoundDevice { .init() }
}

public extension VBDisplayDevice {
    static var `default`: VBDisplayDevice { .matchHost }

    static var fallback: VBDisplayDevice { .init() }

    static var matchHost: VBDisplayDevice {
        guard let screen = NSScreen.main else { return .fallback }

        let resolution = screen.dpi
        guard let size = screen.deviceDescription[.size] as? NSSize else { return .fallback }

        let pointHeight = size.height - screen.safeAreaInsets.top

        return VBDisplayDevice(
            id: UUID(),
            name: ProcessInfo.processInfo.vb_hostName,
            width: Int(size.width * screen.backingScaleFactor),
            height: Int(pointHeight * screen.backingScaleFactor),
            pixelsPerInch: Int(resolution.width)
        )
    }

    static var sizeToFit: VBDisplayDevice {
        guard let screen = NSScreen.main,
              let size = screen.deviceDescription[.size] as? NSSize else { return .fallback }

        let reference = VZMacGraphicsDisplayConfiguration(for: screen, sizeInPoints: size)

        return VBDisplayDevice(
            id: UUID(),
            name: ProcessInfo.processInfo.vb_hostName,
            width: reference.widthInPixels,
            height: reference.heightInPixels,
            pixelsPerInch: reference.pixelsPerInch
        )
    }
}

// MARK: - Presets

public struct VBDisplayPreset: Identifiable, Hashable {
    public var id: String { name }
    public var name: String
    public var defaultForGuestType: VBGuestType? = nil
    public var limitToGuestType: VBGuestType? = nil
    public var device: VBDisplayDevice
    public var warning: String? = nil
    public var isAvailable: () -> Bool = { true }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public static func ==(lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

public extension VBDisplayPreset {
    static let fullHD = VBDisplayPreset(
        name: "Full HD",
        defaultForGuestType: .linux,
        device: VBDisplayDevice(
            name: "1920x1080@144",
            width: 1920,
            height: 1080,
            pixelsPerInch: 144
        )
    )

    static let fourK = VBDisplayPreset(
        name: "4K",
        device: .init(
            name: "3840x2160",
            width: 3840,
            height: 2160
        )
    )

    static let four5K = VBDisplayPreset(
        name: "4.5K",
        limitToGuestType: .linux,
        device: .init(
            name: "4480x2520@72",
            width: 4480,
            height: 2520,
            pixelsPerInch: 72
        )
    )

    static let four5KRetina = VBDisplayPreset(
        name: "4.5K Retina",
        defaultForGuestType: .mac,
        limitToGuestType: .mac,
        device: .init(
            name: "4480x2520@218",
            width: 4480,
            height: 2520,
            pixelsPerInch: 218
        )
    )

    static let matchMainDisplay = VBDisplayPreset(
        name: "Match \"\(ProcessInfo.processInfo.vb_mainDisplayName)\"",
        device: .matchHost,
        warning: "If items look too small, choose a HiDPI resolution in the guest’s display settings.",
        isAvailable: {
            /// This preset is only relevant for displays with a notch.
            ProcessInfo.processInfo.vb_mainDisplayHasNotch
        })

    static let sizeToFitMainDisplay = VBDisplayPreset(
        name: "Size to fit in \"\(ProcessInfo.processInfo.vb_mainDisplayName)\"",
        device: .sizeToFit
    )

    static let presets: [VBDisplayPreset] = [
        .fullHD,
        .fourK,
        .four5K,
        .four5KRetina,
        .matchMainDisplay,
        .sizeToFitMainDisplay,
    ]
    
    static func availablePresets(for guestType: VBGuestType) -> [VBDisplayPreset] {
        presets.filter {
            $0.isAvailable()
            && $0.limitToGuestType == nil || $0.limitToGuestType == guestType
        }
    }

    static func defaultPreset(for guestType: VBGuestType) -> VBDisplayPreset {
        presets.first(where: { $0.isAvailable() && $0.defaultForGuestType == guestType }) ?? presets[0]
    }
}

public struct VBNetworkDeviceInterface: Identifiable, Hashable {
    public var id: String
    public var name: String
}

extension VBNetworkDeviceInterface {
    init(_ interface: VZBridgedNetworkInterface) {
        self.id = interface.identifier
        self.name = interface.localizedDisplayName ?? interface.identifier
    }
}

public extension VBNetworkDeviceInterface {
    static let automatic = VBNetworkDeviceInterface(id: VBNetworkDevice.automaticBridgeID, name: "Automatic")
}

public extension VBNetworkDevice {
    static var defaultBridgeInterfaceID: String? {
        VZBridgedNetworkInterface.networkInterfaces.first?.identifier
    }
    
    static var bridgeInterfaces: [VBNetworkDeviceInterface] {
        VZBridgedNetworkInterface.networkInterfaces.map(VBNetworkDeviceInterface.init)
    }
}

// MARK: - Helpers

public extension UInt64 {
    static let storageGigabyte = UInt64(1024 * 1024 * 1024)
    static let storageMegabyte = UInt64(1024 * 1024)
    static let storageTerabyte = storageGigabyte * 1024
}

public extension VBStorageDevice {
    static func validationError(for name: String) -> String? {
        guard !name.isEmpty else {
            return "Name can't be empty."
        }
        do {
            try VZVirtioBlockDeviceConfiguration.validateBlockDeviceIdentifier(name)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static var hostSupportsUSBMassStorage: Bool { true }

    func diskImageExists(for container: VBStorageDeviceContainer) -> Bool {
        let url = container.diskImageURL(for: self)
        return FileManager.default.fileExists(atPath: url.path)
    }
}

public extension VBNetworkDevice {
    static func validateMAC(_ address: String) -> Bool {
        VZMACAddress(string: address) != nil
    }
}

public extension VBMacDevice {
    static let minimumCPUCount: Int = VZVirtualMachineConfiguration.minimumAllowedCPUCount

    static let maximumCPUCount: Int = {
        min(ProcessInfo.processInfo.processorCount, VZVirtualMachineConfiguration.maximumAllowedCPUCount)
    }()

    static let virtualCPUCountRange: ClosedRange<Int> = {
        minimumCPUCount...maximumCPUCount
    }()

    static let minimumMemorySizeInGigabytes = 2

    static let maximumMemorySizeInGigabytes: Int = {
        let value = Swift.min(ProcessInfo.processInfo.physicalMemory, VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        return Int(value / 1024 / 1024 / 1024)
    }()

    static let memorySizeRangeInGigabytes: ClosedRange<Int> = {
        minimumMemorySizeInGigabytes...maximumMemorySizeInGigabytes
    }()
}

public extension VBDisplayDevice {

    static let minimumDisplayWidth = 800
    
    static let minimumDisplayHeight = 600

    static var maximumDisplayWidth = 6016

    static var maximumDisplayHeight = 3384

    static let displayWidthRange: ClosedRange<Int> = {
        minimumDisplayWidth...maximumDisplayWidth
    }()

    static let displayHeightRange: ClosedRange<Int> = {
        minimumDisplayHeight...maximumDisplayHeight
    }()

    static let minimumDisplayPPI = 72

    static let maximumDisplayPPI = 218

    static let displayPPIRange: ClosedRange<Int> = {
        minimumDisplayPPI...maximumDisplayPPI
    }()

}

extension Int {

    static let vb_suggestedVirtualCPUCount: Int = {
        let totalAvailableCPUs = ProcessInfo.processInfo.processorCount

        var virtualCPUCount = totalAvailableCPUs <= 1 ? 1 : totalAvailableCPUs / 2
        virtualCPUCount = Swift.max(virtualCPUCount, VZVirtualMachineConfiguration.minimumAllowedCPUCount)
        virtualCPUCount = Swift.min(virtualCPUCount, VZVirtualMachineConfiguration.maximumAllowedCPUCount)

        return virtualCPUCount
    }()

}

extension UInt64 {

    static let vb_suggestedMemorySize: UInt64 = {
        let hostMemory = ProcessInfo.processInfo.physicalMemory
        var memorySize = hostMemory / 2
        memorySize = Swift.max(memorySize, VZVirtualMachineConfiguration.minimumAllowedMemorySize)
        memorySize = Swift.min(memorySize, VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        return memorySize
    }()

}

public extension ProcessInfo {
    var vb_hostName: String {
        SCDynamicStoreCopyComputerName(nil, nil) as? String ?? "This Mac"
    }
    
    var vb_mainDisplayName: String {
        guard let screen = NSScreen.main else { return "\(vb_hostName)" }
        return screen.localizedName
    }
    
    var vb_mainDisplayHasNotch: Bool { NSScreen.main?.auxiliaryTopLeftArea != nil }
}

public extension NSScreen {
    var dpi: CGSize {
        (deviceDescription[NSDeviceDescriptionKey.resolution] as? CGSize) ?? CGSize(width: 72.0, height: 72.0)
    }
}

// MARK: - Duplication Support

public extension VBMacConfiguration {
    /// Creates a copy of the configuration that can be used to set up a new virtual machine with the same configuration.
    func duplicate() throws -> VBMacConfiguration {
        var copy = self

        /// Reset provisioning UUID.
        copy.provisioningUUID = UUID()

        /// Create unique copy of provisioning with Keychain item pointing to the new UUID.
        if let provisioning {
            copy.provisioning = try provisioning.duplicate(destinationUUID: copy.provisioningUUID)
        }

        /// Currently only the boot volume configuration is duplicated.
        /// A boot disk that's linked to a base image belongs to its virtual machine alone,
        /// so a configuration copied from it gets a regular boot disk of the same size.
        copy.hardware.storageDevices = hardware.storageDevices.filter { $0.isBootVolume }.map { device in
            guard let linked = device.linkedImage else { return device }

            var image = VBManagedDiskImage.managedBootImage
            image.size = linked.overlay.size

            var device = device
            device.backing = .managedImage(image)
            return device
        }

        return copy
    }
}

extension VBMacProvisioningConfiguration {
    func duplicate(destinationUUID: UUID) throws -> VBMacProvisioningConfiguration {
        var copy = self
        try copy._password.duplicate(newAccount: destinationUUID.uuidString)
        return copy
    }
}

// MARK: - Templates

/// Represents a template that can be applied to the configuration of a virtual machine.
///
/// Currently the app dynamically offers configuration templates based on a user's existing virtual machines, but this will be
/// expanded in the future to allow arbitrary configuration templates that are not tied to existing virtual machines,.
///
/// > Tip: To set a VM's configuration to a template, use ``VBMacConfiguration/apply(template:)``.
public struct VBConfigurationTemplate: Identifiable, Hashable, Codable {
    public private(set) var id: String
    public var name: String

    /// This is made private because clients are not supposed to access it directly.
    ///
    /// To set a VM's configuration to a template, use ``VBMacConfiguration/apply(template:)``.
    fileprivate var configuration: VBMacConfiguration

    public var systemType: VBGuestType { configuration.systemType }

    public init(id: String, name: String, configuration: VBMacConfiguration) {
        self.id = id
        self.name = name
        self.configuration = configuration
    }

    public init(referencing virtualMachine: VBVirtualMachine) {
        self.init(
            id: virtualMachine.id,
            name: virtualMachine.name,
            configuration: virtualMachine.configuration
        )
    }
}

public extension VBMacConfiguration {
    /// Replaces this configuration with a duplicate of the configuration from the template.
    mutating func apply(template: VBConfigurationTemplate, includingStorageDevices: Bool) throws {
        var duplicate = try template.configuration.duplicate()

        /// Restore our current storage devices when excluding storage from duplicate.
        /// This is used when applying a configuration for a virtual machine in a post-install context.
        if !includingStorageDevices {
            duplicate.hardware.storageDevices = hardware.storageDevices
        }

        self = duplicate
    }
}
