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
actor EmbeddedGuestAppArchive {
    static let shared = EmbeddedGuestAppArchive(appURL: Bundle.embeddedGuestApp.bundleURL)

    private let appURL: URL
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("VirtualBuddyGuestApp-\(UUID().uuidString)", isDirectory: true)
    private var cachedURL: URL?
    private var creation: Task<URL, Error>?

    init(appURL: URL) {
        self.appURL = appURL
    }

    func url() async throws -> URL {
        if let creation { return try await creation.value }

        /// macOS may purge temporary files while VirtualBuddy is still running.
        if let cachedURL, FileManager.default.isReadableFile(atPath: cachedURL.path) { return cachedURL }
        cachedURL = nil

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("VirtualBuddyGuest.zip")
        let creation = Task(priority: .utility) { [appURL] in
            try await GuestAppArchive.create(from: appURL, at: url)
            return url
        }
        self.creation = creation
        defer { self.creation = nil }

        do {
            let result = try await creation.value
            cachedURL = result
            return result
        } catch {
            removeArchive()
            throw error
        }
    }

    /// Synchronous so the host can remove its own directory before exiting, after guest sessions have stopped.
    nonisolated func removeArchive() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Packs and unpacks the VirtualBuddyGuest app for delivery over the connection between host and guest.
public enum GuestAppArchive {
    /// Called by the host at termination, once no guests are using the shared archive.
    public static func removeCachedArchive() {
        EmbeddedGuestAppArchive.shared.removeArchive()
    }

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
            throw GuestAppUpdateInstaller.Rejection("The guest app update doesn't contain an app.")
        }

        do {
            try bundle.validateCodeSignature()
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain {
            /// A verifier that couldn't read the app can try again. Only reject known validation failures.
            switch OSStatus(error.code) {
            case errSecCSUnsigned, errSecCSUnsignedNestedCode, errSecCSSignatureFailed, errSecCSSignatureInvalid,
                 errSecCSResourcesInvalid, errSecCSBadResource, errSecCSResourcesNotSealed, errSecCSResourcesNotFound:
                throw GuestAppUpdateInstaller.Rejection(error.localizedDescription)
            default:
                throw error
            }
        }

        guard try GuestAppBuild(bundle: bundle) == build else {
            throw GuestAppUpdateInstaller.Rejection("The guest app update doesn't have the build that was announced by the host.")
        }

        return bundle
    }

    private static func ditto(_ arguments: [String]) async throws {
        try await GuestAppProcess.run("/usr/bin/ditto", arguments: arguments)
    }
}

/// Both the ZIP and disk image tools can emit more diagnostics than fit in a pipe.
enum GuestAppProcess {
    static func run(_ executable: String, arguments: [String]) async throws {
        let process = Process()
        let url = URL(fileURLWithPath: executable)
        process.executableURL = url
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe

        try Task.checkCancellation()
        async let diagnostics = drainDiagnostics(errorPipe.fileHandleForReading)
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                    if Task.isCancelled, process.isRunning { process.terminate() }
                } catch {
                    process.terminationHandler = nil
                    // Give the reader EOF even when the child never started.
                    try? errorPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        try Task.checkCancellation()

        guard status == 0 else {
            let message = await diagnostics
            throw Failure("\(url.lastPathComponent) failed with exit code \(status). \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Keep the end of the diagnostic, including the reason the image generator failed.
    private static func drainDiagnostics(_ reader: FileHandle) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let limit = 16 * 1024
                var data = Data()
                while let chunk = try? reader.read(upToCount: limit), !chunk.isEmpty {
                    data.append(chunk)
                    if data.count > limit { data.removeFirst(data.count - limit) }
                }
                try? reader.close()
                continuation.resume(returning: String(decoding: data, as: UTF8.self))
            }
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
