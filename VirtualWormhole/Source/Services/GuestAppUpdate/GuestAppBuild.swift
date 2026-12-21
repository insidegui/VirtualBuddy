import Foundation

/// Identifies a build of the VirtualBuddyGuest app, with what's needed to tell whether it can replace another one.
public struct GuestAppBuild: Codable, Sendable, Equatable {
    /// The build's `CFBundleVersion`.
    public let version: Int
    /// The CDHash of the app's executable, as a lowercase hexadecimal string.
    public let cdHash: String
    /// The build's `LSMinimumSystemVersion`.
    public let minimumSystemVersion: String

    public init(version: Int, cdHash: String, minimumSystemVersion: String) {
        self.version = version
        self.cdHash = cdHash.lowercased()
        self.minimumSystemVersion = minimumSystemVersion
    }

    /// Whether the build can run on the specified version of macOS.
    ///
    /// A build that doesn't declare a valid minimum system version is never considered to be supported.
    public func supports(_ systemVersion: OperatingSystemVersion) -> Bool {
        guard let minimum = OperatingSystemVersion(versionString: minimumSystemVersion) else { return false }

        return systemVersion.isAtLeast(minimum)
    }

    /// Whether the build should replace the specified build on a guest running the specified version of macOS.
    ///
    /// These are the same rules that apply to the app in the guest disk image: the builds have to be different,
    /// the replacement can't be older than what's installed, and it must support the guest's operating system.
    /// Builds with the same version can replace each other, which is what allows development builds to be updated.
    public func isUpdate(over installed: GuestAppBuild, on systemVersion: OperatingSystemVersion) -> Bool {
        installed.isOutdated(comparedTo: self) && supports(systemVersion)
    }

    /// Whether the build would be replaced by the specified build, leaving aside what the guest's operating system supports.
    public func isOutdated(comparedTo current: GuestAppBuild) -> Bool {
        cdHash != current.cdHash && current.version >= version
    }
}

public extension OperatingSystemVersion {
    /// Parses a version with one to three numeric components, such as the value of `LSMinimumSystemVersion`.
    init?(versionString: String) {
        let components = versionString.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }

        let numbers = components.compactMap { Int($0) }
        guard numbers.count == components.count, let major = numbers.first, major > 0 else { return nil }

        self.init(
            majorVersion: major,
            minorVersion: numbers.count > 1 ? numbers[1] : 0,
            patchVersion: numbers.count > 2 ? numbers[2] : 0
        )
    }

    func isAtLeast(_ other: OperatingSystemVersion) -> Bool {
        (majorVersion, minorVersion, patchVersion) >= (other.majorVersion, other.minorVersion, other.patchVersion)
    }
}
