//
//  GuestAdditionsDiskImage.swift
//  VirtualCore
//
//  Created by Guilherme Rambo on 07/03/23.
//

import Foundation
import ManagedPreferencesKit
import Virtualization
import CryptoKit
import UniformTypeIdentifiers
import OSLog
import Combine
import BuddyFoundation

public final class GuestAdditionsDiskImage: ObservableObject {

    private let logger: Logger

    public static let `default` = GuestAdditionsDiskImage(source: .embedded)

    /// The disk image that provides the guest app from the specified source.
    ///
    /// There's a single image for the embedded guest app, so every client that needs it gets ``default``,
    /// which makes them all observe and wait for the same installation.
    public static func image(for source: Source) -> GuestAdditionsDiskImage {
        switch source {
        case .embedded: .default
        case .catalog: GuestAdditionsDiskImage(source: source)
        }
    }

    public enum State: CustomStringConvertible {
        case ready
        case downloading
        case installing
        case installFailed(Error)

        public var description: String {
            switch self {
            case .ready: "Ready"
            case .downloading: "Downloading"
            case .installing: "Installing"
            case .installFailed(let error): "Failed: \(error)"
            }
        }
    }

    public enum Source {
        case embedded
        case catalog(_ id: CatalogLegacyGuestAppVersion.ID)

        var loggerName: String {
            switch self {
            case .embedded: "Embedded"
            case .catalog(let id): id
            }
        }

        var initialState: State {
            switch self {
            case .embedded: .ready
            case .catalog: .downloading
            }
        }
    }

    private let source: Source

    @Published public private(set) var state: State

    public init(source: Source) {
        self.source = source
        self.logger = Logger(subsystem: VirtualCoreConstants.subsystemName, category: "\(Self.self)\(source.loggerName)")
        self.state = source.initialState
    }

    private let installationLock = NSLock()

    private var preparedImage: PreparedGuestImage?
    /// Share in-flight work, but check the image again on the next cold boot.
    private var installation: Task<Void, Error>?

    /// Makes sure that the image is installed and up to date, returning once it's safe to attach to a virtual machine.
    ///
    /// Concurrent calls join the installation that's already in progress instead of starting another one.
    /// This matters because generating the image rewrites it, so a virtual machine must never be started while that's happening.
    public func installIfNeeded() async throws {
        let installation = installationLock.withLock {
            if let installation { return installation }

            let installation = Task { try await self.runInstallation() }
            self.installation = installation

            return installation
        }

        try await installation.value
    }

    private func runInstallation() async throws {
        defer { installationLock.withLock { installation = nil } }

        #if DEBUG
        if await simulateInstall() { return }
        #endif

        do {
            let image: PreparedGuestImage
            switch source {
            case .embedded:
                image = try await prepareEmbeddedImage()
            case .catalog(let id):
                try await installCatalogDiskImage(id)
                image = try PreparedGuestImage(at: catalogImageURL(for: id))
            }
            installationLock.withLock { preparedImage = image }
            await MainActor.run { state = .ready }
        } catch {
            installationLock.withLock { preparedImage = nil }
            logger.error("Guest disk image installation failed. \(error, privacy: .public)")
            await MainActor.run { state = .installFailed(error) }
            throw error
        }
    }

    private func installCatalogDiskImage(_ id: CatalogLegacyGuestAppVersion.ID) async throws {
        let app = try await SoftwareCatalog.currentMacCatalog.legacyGuestAppVersions
            .first(where: { $0.id == id })
            .require("Guest app image not found: \(id.quoted).")

        let imagePath = FilePath(catalogImageURL(for: id))

        if imagePath.exists, let digest = try? imagePath.sha384Digest,
           digest.hexString.caseInsensitiveCompare(app.sha384) == .orderedSame {
            logger.debug("Catalog disk image already installed at \(imagePath)")
            return
        }

        logger.debug("Downloading image from \(app.url, privacy: .public)")

        await MainActor.run { self.state = .downloading }

        let request = URLRequest(url: app.url)
        let (fileURL, response) = try await URLSession.shared.download(for: request)

        let status = try (response as? HTTPURLResponse).require("Invalid guest disk image response.").statusCode
        try (status == 200).require("HTTP \(status).")

        await MainActor.run { self.state = .installing }

        logger.debug("Copying image to \(imagePath)")

        let digest = try FilePath(fileURL).sha384Digest
        try (digest.hexString.caseInsensitiveCompare(app.sha384) == .orderedSame).require("The downloaded guest disk image doesn’t match the catalog.")
        try FileManager.default.createDirectory(at: imagesRootURL, withIntermediateDirectories: true)
        try Data(contentsOf: fileURL, options: .mappedIfSafe).write(to: imagePath.url, options: .atomic)

        logger.notice("Image installed for \(id, privacy: .public): \(imagePath, privacy: .public)")
    }

    private func prepareEmbeddedImage() async throws -> PreparedGuestImage {
        let name = EmbeddedGuestImageName(
            buildSuffix: VBBuildType.current.guestAdditionsImageSuffix ?? "",
            digest: try GuestAppBundleDigest.compute(for: Bundle.embeddedGuestApp.bundleURL)
        )
        let cache = GuestImageCache(directory: imagesRootURL)
        let image: PreparedGuestImage
        if let existing = cache.existing(name) {
            logger.debug("Using verified guest disk image \(name.fileName, privacy: .public)")
            image = existing
        } else {
            await MainActor.run { state = .installing }
            image = try await cache.generate(name) { directory in
                try await writeGuestImage(named: name, in: directory)
            }
            logger.notice("Guest additions disk image generated: \(name.fileName, privacy: .public)")
        }

        do {
            try cache.prune(keeping: name)
        } catch {
            logger.warning("Couldn’t remove superseded guest images: \(error, privacy: .public)")
        }

        return image
    }

    // MARK: File Paths

    private var generatorScriptURL: URL {
        get throws {
            guard let url = Bundle.virtualCore.url(forResource: "CreateGuestImage", withExtension: "sh") else {
                throw Failure("Couldn't get CreateGuestImage.sh URL within VirtualCore bundle")
            }

            guard FileManager.default.fileExists(atPath: url.path) else {
                throw Failure("CreateGuestImage.sh doesn't exist at \(url.path)")
            }

            return url
        }
    }

    static let imagesRootURL: URL = URL.defaultVirtualBuddyLibraryURL.appendingPathComponent("_GuestImage")

    private var imagesRootURL: URL { Self.imagesRootURL }

    private func catalogImageURL(for id: CatalogLegacyGuestAppVersion.ID) -> URL {
        imagesRootURL
            .appendingPathComponent(id)
            .appendingPathExtension("dmg")
    }

    /// Only an image that completed preparation and is still present and unchanged may be attached.
    public var installedImageURL: URL? {
        installationLock.withLock { preparedImage?.currentURL }
    }

    /// Keep tool output in the log. The alert and toolbar only need the last error, not
    /// deprecation warnings printed by hdiutil while ejecting the staging volume.
    static func failureReason(_ error: Error) -> String {
        let reason = error.localizedDescription.split(whereSeparator: \.isNewline).reversed()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.contains("hdiutil: WARNING:") } ?? "Couldn’t prepare the guest disk image."
        return reason.count > 512 ? "…" + reason.suffix(512) : reason
    }

    // MARK: Installation

    private func writeGuestImage(named name: EmbeddedGuestImageName, in directory: URL) async throws {
        let scriptPath = try generatorScriptURL.path
        let guestPath = Bundle.embeddedGuestApp.bundlePath
        let size = computeImageSizeInMB(guestAppURL: Bundle.embeddedGuestApp.bundleURL)

        let args: [String] = [
            scriptPath,
            guestPath,
            name.digest,
            "\(size)MB",
            name.baseName,
            directory.path
        ]

        try await GuestAppProcess.run("/bin/sh", arguments: args)
    }

}

public extension Bundle {
    /// Bundle of the VirtualBuddyGuest app embedded in the app's main bundle.
    static let embeddedGuestApp: Bundle = {
        #if DEBUG
        /// Allow using SwiftUI previews with VirtualUI target selected without having to embed VirtualBuddyGuest.app inside VirtualUI.
        guard !ProcessInfo.isSwiftUIPreview else { return Bundle.main }
        #endif
        do {
            guard let url = Bundle.main.sharedSupportURL?.appendingPathComponent("VirtualBuddyGuest.app") else {
                throw Failure("Couldn't get VirtualBuddyGuest.app URL within main app bundle")
            }

            guard FileManager.default.fileExists(atPath: url.path) else {
                throw Failure("VirtualBuddyGuest.app doesn't exist at \(url.path)")
            }

            guard let bundle = Bundle(url: url) else {
                throw Failure("Failed to construct bundle for embedded guest app at \(url.path(percentEncoded: false)).")
            }

            return bundle
        } catch {
            preconditionFailure("\(error)")
        }
    }()

    var minimumSystemVersion: SoftwareVersion {
        guard let versionString: String = self.infoPlistValue(for: "LSMinimumSystemVersion") else { return .empty }
        return SoftwareVersion(string: versionString) ?? .empty
    }
}

public extension SoftwareVersion {
    /// Version of the VirtualBuddyGuest app embedded in the app's main bundle.
    static let embeddedGuestApp = Bundle.embeddedGuestApp.softwareVersion
}

// MARK: - Virtualization Extensions

extension VZVirtioBlockDeviceConfiguration {

    static func guestAdditionsDisk(for configuration: VBMacConfiguration, preferences: ManagedPreferenceReader<VirtualBuddyManagedPreferences> = VirtualBuddyManagedPreferences.schema.reader()) async throws -> VZVirtioBlockDeviceConfiguration? {
        guard let url = guestAdditionsImageURL(for: configuration, preferences: preferences) else { return nil }

        return try guestAdditionsDisk(imageURL: url)
    }

    /// The installed guest additions image that should be attached for the configuration,
    /// or `nil` if the policy forbids it or the image isn't available.
    static func guestAdditionsImageURL(for configuration: VBMacConfiguration, preparedImage: GuestAdditionsDiskImage? = nil, preferences: ManagedPreferenceReader<VirtualBuddyManagedPreferences> = VirtualBuddyManagedPreferences.schema.reader()) -> URL? {
        guard !preferences.value(for: .disableGuestApp, default: false) else {
            VirtualBuddyManagedPreferences.logger.notice("Guest app installer disk omitted by DisableGuestApp")
            return nil
        }
        let image = preparedImage ?? GuestAdditionsDiskImage.image(for: configuration.guestAppDiskImageSource)
        return image.installedImageURL
    }

    static func guestAdditionsDisk(imageURL: URL) throws -> VZVirtioBlockDeviceConfiguration {
        let guestAttachment = try VZDiskImageStorageDeviceAttachment(url: imageURL, readOnly: true)

        return VZVirtioBlockDeviceConfiguration(attachment: guestAttachment)
    }

}

// MARK: - Image Size Calculation

private extension GuestAdditionsDiskImage {
    /// Fallback size in case image size can't be calculated.
    static let defaultImageSizeInMB = 32

    /// Just being paranoid in case size computation goes haywire and ends up computing a huge image size.
    static let maxImageSizeInMB = 128

    /// Increase image size slightly when compared to guest app size to account for extra space needed for disk image.
    static let imageSizeMultiplier: Double = 1.1

    func computeImageSizeInMB(guestAppURL: URL) -> Int {
        do {
            guard let enumerator = FileManager.default.enumerator(at: guestAppURL, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .contentTypeKey], options: [], errorHandler: { url, error in
                self.logger.warning("Error enumerating guest app contents at \(url.lastPathComponent, privacy: .public) - \(error, privacy: .public)")
                return true
            }) else {
                throw Failure("Failed to create directory enumerator.")
            }

            var totalSize: Int = 0

            while let file = enumerator.nextObject() as? URL {
                let values = try file.resourceValues(forKeys: [.contentTypeKey, .totalFileAllocatedSizeKey, .fileSizeKey])

                guard let type = values.contentType else {
                    throw Failure("Content type not available for \(file.lastPathComponent)")
                }

                guard !type.conforms(to: .directory) else { continue }

                guard let size = values.totalFileAllocatedSize else {
                    throw Failure("File size not available for \(file.lastPathComponent)")
                }

                // Compressed files may take more space on the HFS+ guest volume.
                totalSize += max(size, values.fileSize ?? 0)
            }

            let totalSizeMB = max(Self.defaultImageSizeInMB, Int(ceil(Double(totalSize) * Self.imageSizeMultiplier / 1_000_000)))

            logger.info("Calculated guest disk image size: \(totalSizeMB, privacy: .public)MB")

            guard totalSizeMB <= Self.maxImageSizeInMB else {
                logger.warning("Calculated guest image size exceeds the limit of \(Self.maxImageSizeInMB) MB.")
                return Self.maxImageSizeInMB
            }

            return totalSizeMB
        } catch {
            logger.fault("Error computing total guest disk image size. \(error, privacy: .public)")
            return Self.defaultImageSizeInMB
        }
    }

}

extension VBBuildType {
    var guestAdditionsImageSuffix: String? {
        switch self {
        case .debug: "_Debug"
        case .betaDebug: "_Beta_Debug"
        case .release: nil
        case .betaRelease: "_Beta"
        case .devRelease: "_Dev"
        }
    }
}

extension FilePath {
    var sha384Digest: Data {
        get throws { try Data(contentsOf: url, options: .mappedIfSafe).sha384Digest }
    }
}

extension Data {
    var sha384Digest: Data { Data(SHA384.hash(data: self)) }
}

// MARK: - Debug Simulation

#if DEBUG
private extension GuestAdditionsDiskImage {
    func simulateInstall() async -> Bool {
        guard UserDefaults.standard.bool(forKey: "VBSimulateGuestDiskImageGeneration") else {
            return false
        }

        logger.debug("Guest disk image will not be generated because VBSimulateGuestDiskImageGeneration is enabled.")

        await MainActor.run {
            state = .installing
        }

        let delaySeconds = UserDefaults.standard.integer(forKey: "VBDelayGuestDiskImageGenerationBySeconds")
        if delaySeconds > 0 {
            logger.debug("Simulating guest disk image install with custom delay of \(delaySeconds) seconds")

            try? await Task.sleep(for: .seconds(delaySeconds))
        } else {
            logger.debug("Simulating guest disk image install with default delay")

            try? await Task.sleep(for: .seconds(3))
        }

        guard !UserDefaults.standard.bool(forKey: "VBSimulateGuestDiskImageGenerationError") else {
            logger.debug("Simulating guest disk image install error.")
            installationLock.withLock { preparedImage = nil }
            await MainActor.run {
                state = .installFailed("This is a simulated error for debugging.")
            }
            return true
        }

        logger.debug("Simulated guest disk image install completed")

        await MainActor.run {
            state = .ready
        }

        return true
    }
}
#endif
