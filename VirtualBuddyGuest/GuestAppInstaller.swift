import Cocoa
import OSLog
import VirtualCore
import VirtualWormhole

final class GuestAppInstaller {

    private lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: String(describing: Self.self))

    func installIfNeeded() throws {
        do {
            let needsUpdate = mountedGuestImageNeedsInstall

            guard !needsUpdate else {
                logger.notice("🚀 Relaunching from mounted image for update")
                try NSApplication.shared.relaunch(at: mountedImageAppURL.path)
                return
            }

            guard needsInstall else {
                logger.debug("Install not needed: running from supported path and update not needed. Path: \(Bundle.main.bundleURL.deletingLastPathComponent().path, privacy: .public)")

                /// Whatever was staged for an update delivered by the host has been installed by now.
                try? FileManager.default.removeItem(at: Self.stagedUpdatesURL)

                return
            }

            let destURL = URL(fileURLWithPath: "/Applications")
                .appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)

            logger.notice("Performing install (running from \(Bundle.main.bundleURL.deletingLastPathComponent().path, privacy: .public), installing to \(destURL.path, privacy: .public))")

            if FileManager.default.fileExists(atPath: destURL.path) {
                logger.debug("Removing existing app at \(destURL.path, privacy: .public)")

                if let runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!).first(where: { $0.bundleURL == destURL }) {
                    logger.debug("Terminating existing app instance")

                    if !runningApp.forceTerminate() {
                        logger.error("Failed to terminate existing app instance")
                    }
                }

                try FileManager.default.removeItem(at: destURL)
            }

            try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: destURL)

            try NSApplication.shared.relaunch(at: destURL.path)
        } catch {
            logger.error("Install failed: \(error, privacy: .public)")

            throw CocoaError(.coderInvalidValue, userInfo: [
                NSLocalizedDescriptionKey: "Failed to install the VirtualBuddyGuest app. This can occur if the Mac user account on the virtual machine can't write to /Applications.",
                NSUnderlyingErrorKey: error
            ])
        }
    }

    var needsInstall: Bool {
        guard !UserDefaults.standard.bool(forKey: "DisableInstall") else { return false }
        return !isRunningFromApplicationsDirectory
    }

    private var isRunningFromApplicationsDirectory: Bool {
        let directories = NSSearchPathForDirectoriesInDomains(.applicationDirectory, .allDomainsMask, true)
        for directory in directories {
            if Bundle.main.bundlePath.hasPrefix(directory) { return true }
        }
        return false
    }

    private var mountedImageAppURL: URL { URL(fileURLWithPath: "/Volumes/Guest/VirtualBuddyGuest.app") }

    /// `true` if there's a VirtualBuddyGuest image mounted at `/Volumes/Guest`
    /// for which the following conditions are true:
    /// 1 - The guest executable in the volume has a different CDHash from this process
    /// 2 - The guest in the volume has a `CFBundleVersion` that's **greater than or equal to** the `CFBundleVersion` of this process
    /// 3 - The guest in the volume supports the current macOS version
    /// 4 - The host hasn't already replaced the guest in the volume by delivering an update over its connection to this app
    private var mountedGuestImageNeedsInstall: Bool {
        guard FileManager.default.fileExists(atPath: "/Volumes/Guest") else { return false }

        logger.debug("Guest volume is mounted, checking app version")

        let imageURL = mountedImageAppURL

        guard imageURL.path != Bundle.main.bundleURL.path else {
            logger.debug("We're the mounted image app, skipping update checks.")
            return false
        }

        guard let imageBundle = Bundle(url: imageURL) else {
            logger.error("Couldn't get bundle at \(imageURL.path, privacy: .public)")
            return false
        }

        guard let minimumVersion = imageBundle.minimumOperatingSystemVersion else {
            logger.error("Couldn't read a valid LSMinimumSystemVersion from image bundle, skipping update")
            return false
        }

        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(minimumVersion) else {
            logger.notice("Image requires macOS \(minimumVersion.majorVersion).\(minimumVersion.minorVersion).\(minimumVersion.patchVersion) or later, skipping update")
            return false
        }

        let imageHash = cdHash(for: imageBundle)

        /// The image stays the same for as long as the virtual machine is running, even after the host has delivered a newer build.
        /// Without this, two builds with the same CFBundleVersion would keep replacing each other.
        if let imageHash, imageHash.hexString == Self.supersededImageCDHash {
            logger.debug("Image has been superseded by an update delivered by the host, ignoring")
            return false
        }

        /// Fail open when trying to read CDHashes fails. Reinstalling the same build is better than
        /// potentially skipping install of a different build just because this check has failed.
        if let imageHash,
           let currentHash = cdHash(for: .main)
        {
            guard currentHash != imageHash else {
                logger.debug("Image CDHash is same as current CDHash")
                return false
            }

            logger.notice("Image CDHash differs from current CDHash (image: \(imageHash.hexString.quoted, privacy: .public); current: \(currentHash.hexString.quoted, privacy: .public))")
        }

        guard let imageBundleVersion = imageBundle.bundleVersion else {
            logger.error("Couldn't find CFBundleVersion in image bundle")
            return false
        }

        guard let currentBundleVersion = Bundle.main.bundleVersion else {
            logger.error("Couldn't find CFBundleVersion in current bundle")
            return false
        }

        guard imageBundleVersion >= currentBundleVersion else {
            logger.debug("Image build ID differs from current build ID, but image has a lower CFBundleVersion (\(imageBundleVersion, privacy: .public)), ignoring")
            return false
        }

        logger.notice("Mounted image qualifies for update with CFBundleVersion \(imageBundleVersion, privacy: .public)")

        return true
    }

    private func cdHash(for bundle: Bundle) -> Data? {
        do {
            return try bundle.executableCDHash()
        } catch {
            logger.error("Error reading CDHash for bundle at \(bundle.bundleURL.path(percentEncoded: false), privacy: .public) - \(error, privacy: .public)")
            return nil
        }
    }

    // MARK: - Updates Delivered by the Host

    /// What allows the host to update this app over its connection, which is how the app gets updated when
    /// the guest disk image is outdated, such as in a virtual machine that was restored from a saved session.
    ///
    /// Returns `nil` if installation is disabled or the build of this app can't be determined.
    func makeUpdateInstaller() -> GuestAppUpdateInstaller? {
        guard !UserDefaults.standard.bool(forKey: "DisableInstall"), let installedBuild = currentBuild else { return nil }

        return GuestAppUpdateInstaller(installedBuild: installedBuild) { archive, build in
            let appURL = try await Self.stageUpdate(from: archive, expecting: build)

            return { GuestAppInstaller().applyUpdate(stagedAt: appURL) }
        }
    }

    /// The build of this app, which is reported to the host and compared against the build that it offers.
    /// `nil` if it can't be determined, in which case the host can't update this app over its connection.
    private(set) lazy var currentBuild: GuestAppBuild? = {
        do {
            return try GuestAppBuild(bundle: .main)
        } catch {
            logger.error("Updates from the host are unavailable because the current build couldn't be read: \(error, privacy: .public)")

            return nil
        }
    }()

    /// Where updates delivered by the host are unpacked, before being installed the same way as the app in the guest disk image.
    private static let stagedUpdatesURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("VirtualBuddyGuestUpdate", isDirectory: true)

    private static func stageUpdate(from archive: URL, expecting build: GuestAppBuild) async throws -> URL {
        let directory = stagedUpdatesURL.appendingPathComponent(UUID().uuidString, isDirectory: true)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            return try await GuestAppArchive.extract(archive, expecting: build, into: directory).bundleURL
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Quits this app and launches the staged update, which then installs itself over this app because it's not running from the Applications directory.
    @MainActor
    private func applyUpdate(stagedAt appURL: URL) {
        logger.notice("🚀 Relaunching from update delivered by the host")

        if let imageBundle = Bundle(url: mountedImageAppURL), let imageHash = cdHash(for: imageBundle) {
            Self.supersededImageCDHash = imageHash.hexString
        }

        do {
            try NSApplication.shared.launchAfterTermination(at: appURL.path)

            /// Unlike the relaunch that's done before the app has finished launching, this one lets the app say goodbye to the host.
            ///
            /// Terminating spins the run loop until the app delegate replies, which it does from a task on the main actor.
            /// The main actor can't run that task while it's in the middle of another one, such as the task that delivered the update,
            /// so termination has to be started by the run loop itself.
            RunLoop.main.perform {
                MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
            }
        } catch {
            logger.error("Failed to relaunch from update delivered by the host: \(error, privacy: .public)")
        }
    }

    /// Shared by every build of the app regardless of its bundle identifier, so that a build
    /// that gets installed by an update knows about the image that it has replaced.
    private static let updateDefaults = UserDefaults(suiteName: "codes.rambo.VirtualBuddyGuest.Updates")

    /// The CDHash of the app in the guest disk image that was mounted when the host last delivered an update.
    private static var supersededImageCDHash: String? {
        get { updateDefaults?.string(forKey: "SupersededImageCDHash") }
        set { updateDefaults?.set(newValue, forKey: "SupersededImageCDHash") }
    }

}

extension Bundle {
    var minimumOperatingSystemVersion: OperatingSystemVersion? {
        guard let string = infoDictionary?["LSMinimumSystemVersion"] as? String else { return nil }

        return OperatingSystemVersion(versionString: string)
    }

    var bundleVersion: Int? {
        guard let str = infoDictionary?[kCFBundleVersionKey as String] as? String else { return nil }
        return Int(str)
    }
}

extension NSApplication {
    func relaunch(at path: String) throws {
        try launchAfterTermination(at: path)

        exit(0)
    }

    /// Launches the app at the specified path as soon as this app is no longer running.
    // Credit: Andy Kim (PFMoveApplication)
    func launchAfterTermination(at path: String) throws {
        let pid = ProcessInfo.processInfo.processIdentifier

        let xattrScript = "/usr/bin/xattr -d -r com.apple.quarantine \(path)"
        let script = "(while /bin/kill -0 \(pid) >&/dev/null; do /bin/sleep 0.1; done; \(xattrScript); /usr/bin/open \(path)) &"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            script
        ]

        try proc.run()
    }
}
