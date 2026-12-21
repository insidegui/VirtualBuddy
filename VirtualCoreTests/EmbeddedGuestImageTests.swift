import Foundation
import Testing
@testable import VirtualCore

final class EmbeddedGuestImageTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private static let digest = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    @Test func cachedImageMustStillMatchItsBundleAndContents() async throws {
        let cache = GuestImageCache(directory: directory)
        let name = EmbeddedGuestImageName(buildSuffix: "_Debug", digest: Self.digest)
        let image = try await cache.generate(name) { staging in
            try Data(repeating: 1, count: 1024).write(to: staging.appendingPathComponent(name.fileName))
        }
        let url = try #require(image.currentURL)
        #expect(cache.existing(name)?.currentURL == url)

        let other = EmbeddedGuestImageName(buildSuffix: "_Debug", digest: String(repeating: "b", count: 64))
        try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(other.fileName))
        #expect(cache.existing(other) == nil)

        // Corruption that preserves the filename, length and original extended attributes.
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data([2]))
        try handle.close()
        #expect(cache.existing(name) == nil)
        try FileManager.default.removeItem(at: url)
        #expect(image.currentURL == nil)
        try Data().write(to: url)
        #expect(cache.existing(name) == nil)
        #expect(image.currentURL == nil)
    }

    @Test func failedGenerationDoesNotPublishAnImageOrBlockRetry() async throws {
        let cache = GuestImageCache(directory: directory)
        let name = EmbeddedGuestImageName(buildSuffix: "", digest: Self.digest)
        let leftover = directory.appendingPathComponent("staging_\(name.baseName)")
        try Data().write(to: leftover)
        await #expect(throws: CocoaError.self) {
            try await cache.generate(name) { staging in
                try Data(repeating: 0, count: 512).write(to: staging.appendingPathComponent(name.fileName))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [leftover.lastPathComponent])
        let image = try await cache.generate(name) { staging in
            try Data(repeating: 1, count: 512).write(to: staging.appendingPathComponent(name.fileName))
        }
        #expect(image.currentURL != nil)
    }

    @Test func pruningPreservesInUseImagesAndDirectories() async throws {
        let cache = GuestImageCache(directory: directory)
        let old = EmbeddedGuestImageName(buildSuffix: "_Beta_Debug", digest: Self.digest)
        let current = EmbeddedGuestImageName(buildSuffix: "_Beta_Debug", digest: String(repeating: "f", count: 64))
        let folder = directory.appendingPathComponent("VirtualBuddyGuest_2.3_Beta_Debug.dmg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let oldURL = directory.appendingPathComponent(old.fileName)
        do {
            let image = try await cache.generate(old) { staging in
                try Data(repeating: 1, count: 512).write(to: staging.appendingPathComponent(old.fileName))
            }
            try cache.prune(keeping: current)
            #expect(image.currentURL == oldURL)
        }
        try cache.prune(keeping: current)
        #expect(!FileManager.default.fileExists(atPath: oldURL.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test(.timeLimit(.minutes(1))) func generatorReportsTheFinalErrorEvenWithLargeOutput() async throws {
        let failure = await #expect(throws: Failure.self) {
            try await GuestAppProcess.run("/bin/sh", arguments: ["-c", "yes progress | head -c 200000; yes diagnostic | head -c 200000 >&2; echo 'copy failed' >&2; exit 1"])
        }
        #expect(failure?.localizedDescription.hasSuffix("copy failed") == true)
        #expect((failure?.localizedDescription.utf8.count ?? 0) < 17 * 1024)
    }

    @Test func imageFailureShowsTheCopyErrorInsteadOfCleanupWarnings() {
        let failure = Failure("cp: No space left on device\nhdiutil: WARNING: 'hdiutil detach' is deprecated.\n")
        #expect(GuestAdditionsDiskImage.failureReason(failure) == "cp: No space left on device")
    }

    @Test func imageIsNamedAfterTheReleaseTrainAndTheGuestAppDigest() {
        #expect(EmbeddedGuestImageName(buildSuffix: "", digest: Self.digest).fileName == "VirtualBuddyGuest-0123456789abcdef.dmg")
        #expect(EmbeddedGuestImageName(buildSuffix: "_Beta", digest: Self.digest).fileName == "VirtualBuddyGuest_Beta-0123456789abcdef.dmg")
        #expect(EmbeddedGuestImageName(buildSuffix: "_Beta", digest: Self.digest).baseName == "VirtualBuddyGuest_Beta-0123456789abcdef")
    }

    @Test(arguments: [
        ("", [
            "VirtualBuddyGuest-fedcba9876543210.dmg",
            "VirtualBuddyGuest.dmg", "VirtualBuddyGuest.digest", ".VirtualBuddyGuest.digest",
            "VirtualBuddyGuest_2.3.dmg", "VirtualBuddyGuest_2.3.digest", ".VirtualBuddyGuest_2.2.1.digest"
        ]),
        ("_Beta", [
            "VirtualBuddyGuest_Beta-fedcba9876543210.dmg",
            "VirtualBuddyGuest_Beta.dmg", "VirtualBuddyGuest_Beta.digest", ".VirtualBuddyGuest_Beta.digest",
            "VirtualBuddyGuest_2.3_Beta.dmg", "VirtualBuddyGuest_2.3_Beta.digest"
        ]),
        ("_Debug", [
            "VirtualBuddyGuest_Debug-fedcba9876543210.dmg", "VirtualBuddyGuest_Debug.dmg", "VirtualBuddyGuest_2.3_Debug.digest"
        ])
    ])
    func imagesOfOtherBuildsInTheSameReleaseTrainAreSuperseded(suffix: String, files: [String]) {
        let name = EmbeddedGuestImageName(buildSuffix: suffix, digest: Self.digest)

        for file in files {
            #expect(name.supersedes(file), "\(file) should be superseded for \(suffix.isEmpty ? "release" : suffix)")
        }
    }

    @Test func currentImageOtherReleaseTrainsAndCatalogImagesAreKept() {
        let release = EmbeddedGuestImageName(buildSuffix: "", digest: Self.digest)
        let beta = EmbeddedGuestImageName(buildSuffix: "_Beta", digest: Self.digest)
        let debug = EmbeddedGuestImageName(buildSuffix: "_Debug", digest: Self.digest)

        #expect(!release.supersedes(release.fileName))
        #expect(!beta.supersedes(beta.fileName))

        for file in [
            "VirtualBuddyGuest_Beta-fedcba9876543210.dmg", "VirtualBuddyGuest_Beta.dmg", "VirtualBuddyGuest_2.3_Beta.dmg",
            "VirtualBuddyGuest_Debug.dmg", "VirtualBuddyGuest_Dev-fedcba9876543210.dmg",
            "VirtualBuddyGuest_minOS_12.3.dmg", "VirtualBuddyGuest_minOS_13.0.dmg",
            "staging_VirtualBuddyGuest-fedcba9876543210", "VirtualBuddyGuest-fedcba9876543210.dmg.bak", "Unrelated.dmg"
        ] {
            #expect(!release.supersedes(file), "\(file) should be kept by release builds")
        }

        for file in [
            "VirtualBuddyGuest-fedcba9876543210.dmg", "VirtualBuddyGuest.dmg", "VirtualBuddyGuest_2.3.dmg",
            "VirtualBuddyGuest_Beta_Debug-fedcba9876543210.dmg", "VirtualBuddyGuest_2.3_Beta_Debug.dmg",
            "VirtualBuddyGuest_minOS_12.3.dmg"
        ] {
            #expect(!beta.supersedes(file), "\(file) should be kept by beta builds")
        }

        #expect(!debug.supersedes("VirtualBuddyGuest_Beta_Debug-fedcba9876543210.dmg"))
        #expect(!debug.supersedes("VirtualBuddyGuest_2.3_Beta_Debug.dmg"))
    }

    @Test func digestChangesWithAnythingInTheBundle() throws {
        let app = directory.appendingPathComponent("Fixture.app", isDirectory: true)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("code".utf8).write(to: app.appendingPathComponent("Contents/executable"))
        try Data("resource".utf8).write(to: resources.appendingPathComponent("resource"))
        try FileManager.default.createSymbolicLink(atPath: resources.appendingPathComponent("link").path, withDestinationPath: "resource")

        let original = try GuestAppBundleDigest.compute(for: app)
        #expect(original.count == 64)
        #expect(try GuestAppBundleDigest.compute(for: app) == original)

        /// Something that isn't code.
        try Data("changed".utf8).write(to: resources.appendingPathComponent("resource"))
        let changedResource = try GuestAppBundleDigest.compute(for: app)
        #expect(changedResource != original)

        /// The same contents under another name.
        try FileManager.default.moveItem(at: resources.appendingPathComponent("resource"), to: resources.appendingPathComponent("renamed"))
        let renamed = try GuestAppBundleDigest.compute(for: app)
        #expect(renamed != changedResource)

        /// Where a symbolic link leads.
        try FileManager.default.removeItem(at: resources.appendingPathComponent("link"))
        try FileManager.default.createSymbolicLink(atPath: resources.appendingPathComponent("link").path, withDestinationPath: "renamed")
        #expect(try GuestAppBundleDigest.compute(for: app) != renamed)
    }

    @Test func digestDoesNotDependOnWhereTheBundleIs() throws {
        let first = directory.appendingPathComponent("First.app", isDirectory: true)
        let second = directory.appendingPathComponent("Elsewhere/Second.app", isDirectory: true)

        for app in [first, second] {
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try Data("code".utf8).write(to: app.appendingPathComponent("Contents/executable"))
        }

        #expect(try GuestAppBundleDigest.compute(for: first) == GuestAppBundleDigest.compute(for: second))
    }

    @Test func digestDistinguishesFileKindsAndExecutablePermissions() throws {
        let file = directory.appendingPathComponent("resource")
        try Data("target".utf8).write(to: file)
        let resource = try GuestAppBundleDigest.compute(for: directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #expect(try GuestAppBundleDigest.compute(for: directory) != resource)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "target")
        #expect(try GuestAppBundleDigest.compute(for: directory) != resource)
    }

    @Test func outdatedGuestAppIsReportedWithTheWayToUpdateIt() {
        /// A resumed session doesn't have the current guest disk image, whether or not it could've been prepared.
        #expect(GuestAppIssue.resolve(isConnected: true, cannotBeUpdated: true, isRestoredSession: true, diskImageFailure: nil) == .needsRestartToUpdate)
        #expect(GuestAppIssue.resolve(isConnected: true, cannotBeUpdated: true, isRestoredSession: false, diskImageFailure: nil) == .needsManualUpdate)
        /// The guest disk can't be what the app is updated from when it's not there.
        #expect(GuestAppIssue.resolve(isConnected: true, cannotBeUpdated: true, isRestoredSession: false, diskImageFailure: "failed") == .diskImageUnavailable(reason: "failed"))
        #expect(GuestAppIssue.resolve(isConnected: true, cannotBeUpdated: false, isRestoredSession: true, diskImageFailure: nil) == nil)
        #expect(GuestAppIssue.resolve(isConnected: false, cannotBeUpdated: false, isRestoredSession: false, diskImageFailure: nil) == nil)
    }

    @Test func missingGuestDiskOnlyMattersWhenTheGuestAppNeedsIt() {
        #expect(GuestAppIssue.resolve(isConnected: false, cannotBeUpdated: false, isRestoredSession: false, diskImageFailure: "failed") == .diskImageUnavailable(reason: "failed"))
        #expect(GuestAppIssue.resolve(isConnected: true, cannotBeUpdated: false, isRestoredSession: false, diskImageFailure: "failed") == nil)
    }
}
