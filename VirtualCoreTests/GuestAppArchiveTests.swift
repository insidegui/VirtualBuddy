import Foundation
import Testing
import VirtualWormhole
@testable import VirtualCore

final class GuestAppArchiveTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func sharedArchiveIsReusedRebuiltAfterPurgeAndRemovedOnExit() async throws {
        let app = directory.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        try Data("fixture".utf8).write(to: app.appendingPathComponent("resource"))
        let archive = EmbeddedGuestAppArchive(appURL: app)
        defer { archive.removeArchive() }

        async let first = archive.url()
        async let second = archive.url()
        let (url, other) = try await (first, second)
        #expect(url == other)
        let contents = try Data(contentsOf: url)
        #expect(!contents.isEmpty)

        // A cache hit must work without touching the source bundle.
        let moved = directory.appendingPathComponent("Moved.app")
        try FileManager.default.moveItem(at: app, to: moved)
        #expect(try await archive.url() == url)
        try FileManager.default.removeItem(at: url)
        await #expect(throws: Failure.self) { try await archive.url() }
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))

        try FileManager.default.moveItem(at: moved, to: app)
        let rebuilt = try await archive.url()
        #expect(try !Data(contentsOf: rebuilt).isEmpty)
        archive.removeArchive()
        #expect(!FileManager.default.fileExists(atPath: rebuilt.deletingLastPathComponent().path))
    }

    @Test(.timeLimit(.minutes(1)))
    func dittoDrainsMoreThanAPipeOfDiagnostics() async throws {
        let app = directory.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        // Each unreadable resource produces a separate diagnostic, well over the pipe's capacity in total.
        for index in 0..<1200 {
            let file = app.appendingPathComponent("UnreadableResource-\(index).txt")
            try Data("fixture".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        }

        let result = await #expect(throws: Failure.self) {
            try await GuestAppArchive.create(from: app, at: directory.appendingPathComponent("fixture.zip"))
        }
        #expect(result?.localizedDescription.contains("UnreadableResource-") == true)
        #expect((result?.localizedDescription.utf8.count ?? 0) < 17 * 1024)
    }

    @Test func missingAppIsRejectedButFileSystemFailuresAreRetryable() async throws {
        let resource = directory.appendingPathComponent("resource.txt")
        let zip = directory.appendingPathComponent("fixture.zip")
        let destination = directory.appendingPathComponent("unpacked", isDirectory: true)
        let build = GuestAppBuild(version: 1, cdHash: "aa", minimumSystemVersion: "14")
        try Data("fixture".utf8).write(to: resource)
        try await GuestAppArchive.create(from: resource, at: zip)
        await #expect(throws: GuestAppUpdateInstaller.Rejection.self) {
            try await GuestAppArchive.extract(zip, expecting: build, into: destination)
        }
        try FileManager.default.removeItem(at: zip)
        await #expect(throws: Failure.self) {
            try await GuestAppArchive.extract(zip, expecting: build, into: destination)
        }
    }
}
