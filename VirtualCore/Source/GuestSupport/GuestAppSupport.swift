import Foundation

/// Features supported by the guest OS and the configured guest app version.
public enum GuestAppSupport: Hashable, Sendable {
    case unsupported
    case sharedFoldersOnly
    case full

    public static let minimumSystemVersion: SoftwareVersion = "13"

    static func resolve(
        guestType: VBGuestType,
        guestVersion: SoftwareVersion?,
        latestMinimumVersion: SoftwareVersion,
        guestAppVersion: CatalogLegacyGuestAppVersion.ID?,
        legacyApps: [CatalogLegacyGuestAppVersion]
    ) -> Self {
        guard guestType == .mac else { return .unsupported }

        if let guestVersion, guestVersion > .empty {
            guard guestVersion >= minimumSystemVersion else { return .unsupported }
            if guestVersion < latestMinimumVersion { return .sharedFoldersOnly }
        } else if let legacy = legacyApps.first(where: { $0.id == guestAppVersion }),
                  legacy.minGuestVersion < legacy.maxGuestVersion,
                  legacy.maxGuestVersion <= minimumSystemVersion {
            // Imported VMs may only have an explicit legacy app selection to
            // identify their OS. Keep recognizing archived macOS 12 selections.
            return .unsupported
        }

        // An override selects an archived app, even on an OS that can run the
        // latest app. Archived apps cannot communicate with the current host.
        return guestAppVersion == nil ? .full : .sharedFoldersOnly
    }
}

/// What the host knows about the guest app in a running virtual machine.
public enum GuestAppConnectionStatus: Hashable, Sendable {
    /// The guest app is turned off in the virtual machine's settings.
    case disabled
    /// Legacy guest apps can't communicate with the host, so there's no way to tell whether they're running.
    case unknown
    case disconnected
    case connected

    /// Returns `nil` when the guest can't run the guest app.
    static func resolve(support: GuestAppSupport, isEnabled: Bool, isConnected: Bool) -> Self? {
        switch support {
        case .unsupported: nil
        case .sharedFoldersOnly: isEnabled ? .unknown : .disabled
        case .full: isEnabled ? (isConnected ? .connected : .disconnected) : .disabled
        }
    }
}

/// Something about the guest app in a running virtual machine that the user has to do something about.
public enum GuestAppIssue: Hashable, Sendable {
    /// The guest app is outdated and can't update itself, in a virtual machine that was resumed from a saved session.
    /// Such a virtual machine doesn't have the current guest disk image, which it gets by being shut down and started again.
    case needsRestartToUpdate
    /// The guest app is outdated and didn't update itself, even though the current guest disk image is attached.
    /// It has to be installed from the guest disk by hand.
    case needsManualUpdate
    /// The guest disk image couldn't be prepared, so the virtual machine is running without it
    /// and the guest app can't be installed or updated from it.
    case diskImageUnavailable(reason: String)

    static func resolve(isConnected: Bool, cannotBeUpdated: Bool, isRestoredSession: Bool, diskImageFailure: String?) -> Self? {
        if cannotBeUpdated {
            if isRestoredSession { return .needsRestartToUpdate }
            if diskImageFailure == nil { return .needsManualUpdate }
        }

        /// A guest app that's connected and current has no use for the guest disk image.
        if let diskImageFailure, cannotBeUpdated || !isConnected { return .diskImageUnavailable(reason: diskImageFailure) }

        return nil
    }
}

public extension VBMacConfiguration {
    @MainActor
    func allowsClipboardSharing(for guestVersion: SoftwareVersion?) -> Bool {
        clipboardSharingEnabled && (systemType == .linux || (guestAdditionsEnabled && guestAppSupport(for: guestVersion) == .full))
    }

    @MainActor
    func guestAppSupport(for guestVersion: SoftwareVersion?) -> GuestAppSupport {
        GuestAppSupport.resolve(
            guestType: systemType,
            guestVersion: guestVersion,
            latestMinimumVersion: Bundle.embeddedGuestApp.minimumSystemVersion,
            guestAppVersion: guestAppVersion,
            legacyApps: SoftwareCatalog.currentMacCatalog.legacyGuestAppVersions
        )
    }
}

@MainActor
extension VBVirtualMachine {
    /// Whether this configuration permits clipboard sharing. A macOS guest
    /// still needs a connected guest app. Linux uses a separate SPICE channel.
    public var clipboardSharingEnabled: Bool {
        configuration.allowsClipboardSharing(for: guestSystemVersion)
    }

    public var guestAppSupport: GuestAppSupport {
        configuration.guestAppSupport(for: guestSystemVersion)
    }

    private var guestSystemVersion: SoftwareVersion? {
        guard configuration.systemType == .mac else { return nil }
        let catalog = SoftwareCatalog.currentMacCatalog
        return [metadata.remoteInstallImageURL, metadata.installImageURL]
            .compactMap { $0 }
            .lazy.compactMap { catalog.resolvedRestoreImage(matching: $0, guestType: .mac)?.version }
            .first
    }
}
