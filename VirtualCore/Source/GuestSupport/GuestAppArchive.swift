import Foundation
import Security
import OSLog
import BuddyFoundation
import VirtualWormhole

public extension GuestAppBuild {
    /// Reads the build of the VirtualBuddyGuest app in the specified bundle.
    init(bundle: Bundle) throws {
        guard let version = (bundle.infoDictionary?[kCFBundleVersionKey as String] as? String).flatMap(Int.init) else {
            throw Failure("Couldn't read CFBundleVersion from \(bundle.bundleURL.lastPathComponent).")
        }
        guard let minimumSystemVersion = bundle.infoDictionary?["LSMinimumSystemVersion"] as? String else {
            throw Failure("Couldn't read LSMinimumSystemVersion from \(bundle.bundleURL.lastPathComponent).")
        }

        self.init(version: version, cdHash: try bundle.executableCDHash().hexString, minimumSystemVersion: minimumSystemVersion)
    }
}

public extension GuestAppUpdateSource {
    /// Offers the VirtualBuddyGuest app that's embedded in the app's main bundle,
    /// or `nil` if its build can't be determined.
    static let embedded: GuestAppUpdateSource? = {
        do {
            let build = try GuestAppBuild(bundle: .embeddedGuestApp)
            let archive = EmbeddedGuestAppArchive.shared

            return GuestAppUpdateSource(build: build) { try await archive.url() }
        } catch {
            Logger(subsystem: VirtualCoreConstants.subsystemName, category: "GuestAppUpdateSource")
                .error("Embedded guest app can't be offered as an update: \(error, privacy: .public)")
            return nil
        }
    }()
}

/// The archive that's used for sending the embedded guest app to virtual machines.
///
/// The embedded app can't change without VirtualBuddy itself being replaced,
/// so there's a single archive that's created the first time a guest needs it and lasts until the app quits.
private actor EmbeddedGuestAppArchive {
    static let shared = EmbeddedGuestAppArchive()

    private var creation: Task<URL, Error>?

    func url() async throws -> URL {
        if let creation { return try await creation.value }

        let creation = Task.detached(priority: .utility) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("VirtualBuddyGuestApp-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let url = directory.appendingPathComponent("VirtualBuddyGuest.zip")
            do {
                try await GuestAppArchive.create(from: Bundle.embeddedGuestApp.bundleURL, at: url)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }

            return url
        }
        self.creation = creation

        do {
            return try await creation.value
        } catch {
            /// Allows the next guest that needs the archive to try again.
            if self.creation == creation { self.creation = nil }
            throw error
        }
    }
}

/// Packs and unpacks the VirtualBuddyGuest app for delivery over the connection between host and guest.
public enum GuestAppArchive {
    /// Creates a zip archive that has the app bundle at its root.
    public static func create(from appURL: URL, at archiveURL: URL) async throws {
        try await ditto(["-c", "-k", "--sequesterRsrc", "--keepParent", appURL.path, archiveURL.path])
    }

    /// Unpacks an archive made by ``create(from:at:)`` into a directory, returning the bundle of the app that's in it.
    ///
    /// The app is only returned if it has the expected build and its code signature is intact,
    /// which rules out an archive that's incomplete, damaged, or not the one that was announced by the host.
    public static func extract(_ archiveURL: URL, expecting build: GuestAppBuild, into directory: URL) async throws -> Bundle {
        try await ditto(["-x", "-k", archiveURL.path, directory.path])

        let apps = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }

        guard apps.count == 1, let bundle = Bundle(url: apps[0]) else {
            throw Failure("The guest app update doesn't contain an app.")
        }

        try bundle.validateCodeSignature()

        guard try GuestAppBuild(bundle: bundle) == build else {
            throw Failure("The guest app update doesn't have the build that was announced by the host.")
        }

        return bundle
    }

    private static func ditto(_ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe

        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        try Task.checkCancellation()

        guard status == 0 else {
            let message = (try? errorPipe.fileHandleForReading.readToEnd()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            throw Failure("ditto failed with exit code \(status). \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

public extension Bundle {
    /// Makes sure that the bundle's code signature is valid for everything in it, including nested code.
    func validateCodeSignature() throws {
        var staticCode: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode)

        guard status == errSecSuccess, let staticCode else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSURLErrorKey: bundleURL])
        }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        status = SecStaticCodeCheckValidity(staticCode, flags, nil)

        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSURLErrorKey: bundleURL])
        }
    }
}
