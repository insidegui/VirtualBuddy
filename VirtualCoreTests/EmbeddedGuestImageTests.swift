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
