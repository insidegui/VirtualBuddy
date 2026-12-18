import Foundation
import Testing
import VirtualWormhole
@testable import VirtualCore

struct BetaProfileTests {
    let audience = "621ba5ab-54b6-4a71-891a-425ac0ce4551"
    let filename = "index-27seed-27-26-15-mountainlion-lion.merged-1.sucatalog.gz"

    private var dataFolder: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "data")
    }

    @Test func repositoryCatalogRoundTripAndTampering() throws {
        let bytes = try Data(contentsOf: dataFolder.appending(path: "beta_profiles_v1.json"))
        let catalog = try BetaProfileCatalog.verified(bytes, allowExpired: true)
        let compact = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: bytes))
        #expect(try BetaProfileCatalog.verified(compact, allowExpired: true) == catalog)
        var altered = BetaProfileCatalog(revision: catalog.revision + 1, profiles: catalog.profiles, expiresAt: catalog.expiresAt)
        altered.signature = catalog.signature
        #expect(throws: BetaProfileError.self) { try BetaProfileCatalog.verified(altered.encoded(), allowExpired: true) }
        for rule in catalog.profiles {
            var file = try Data(contentsOf: dataFolder.appending(path: "BetaProfiles/" + rule.fileName))
            try rule.verify(file)
            file[0] ^= 1
            #expect(throws: BetaProfileError.self) { try rule.verify(file) }
        }
    }

    @Test func hostRechecksSignedFilesWhenOfflineAndRejectsRollback() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = dataFolder
        let index = try Data(contentsOf: repository.appending(path: "beta_profiles_v1.json"))
        let catalog = try BetaProfileCatalog.verified(index, allowExpired: true)
        guard let rule = catalog.profiles.first else { return }
        let file = try Data(contentsOf: repository.appending(path: "BetaProfiles/" + rule.fileName))
        let online = BetaProfileStore(directory: folder) { _ in index } file: { _ in file }
        let request = BetaProfileRequest.profile(id: rule.id, revision: catalog.revision, sha384: rule.sha384)
        // A historical checkout can contain a correctly signed but expired index.
        if let expiry = catalog.expiresAt.flatMap({ ISO8601DateFormatter().date(from: $0) }), expiry <= Date() {
            await #expect(throws: BetaProfileRequestError.expired) { try await online.handle(request) }
            return
        }
        let received = try await online.handle(request)
        #expect(received == file)
        let offline = BetaProfileStore(directory: folder) { _ in throw URLError(.notConnectedToInternet) } file: { _ in
            throw URLError(.notConnectedToInternet)
        }
        let cached = try await offline.handle(request)
        #expect(cached == received)
        try Data("invalid".utf8).write(to: folder.appending(path: rule.fileName))
        await #expect(throws: BetaProfileRequestError.unavailable) { try await offline.handle(request) }
        let stale = BetaProfileStore(directory: folder) { _ in
            try BetaProfileCatalog(revision: 0, profiles: [], expiresAt: nil).encoded()
        } file: { _ in file }
        await #expect(throws: BetaProfileRequestError.stale) { try await stale.handle(.catalog(refresh: true)) }
    }

    private func rule(_ id: String, builds: [String] = [], major: Int = 27) -> BetaProfile {
        BetaProfile(id: id, targetMajor: major, channel: "devbeta",
                    source: .init(min: "27.3.0", maxExclusive: "27.3.1", builds: builds), signedProfile: Data([1]))
    }

    @Test(arguments: ["a-override", "z-override"])
    func wholeReleaseWithNarrowBuildException(_ exceptionID: String) throws {
        let general = BetaProfile(id: "general", targetMajor: 27, channel: "devbeta",
                                  source: .init(min: "26.0.0", maxExclusive: "28.0.0"), signedProfile: Data([1]))
        let exception = rule(exceptionID, builds: ["26C60", "26C62"])
        let index = BetaProfileCatalog(revision: 1, profiles: [general, exception], expiresAt: "2099-01-01T00:00:00Z")
        try index.validate()
        #expect(general.source.builds == nil)
        #expect(index.matches(version: "26.0", build: nil) == [general])
        #expect(index.matches(version: "27.0", build: "26A5000a") == [general])
        #expect(index.matches(version: "27.3", build: "26C60") == [exception])
        #expect(index.matches(version: "27.3", build: "26C62") == [exception])
        #expect(index.matches(version: "27.3", build: "26C61") == [general])
        #expect(index.matches(version: "27.3", build: nil) == [general])
        #expect(index.matches(version: "27.3.1", build: "26C60") == [general])
        #expect(index.matches(version: "27.9.2", build: "26J123") == [general])
        #expect(index.matches(version: "28.0", build: nil).isEmpty)
    }

    @Test func matchesRunningVersionAndPrefersExactBuild() throws {
        let general = rule("general")
        let exact = rule("exact", builds: ["26C60"])
        let upgrade = rule("upgrade", major: 28)
        let index = BetaProfileCatalog(revision: 1, profiles: [exact, upgrade, general], expiresAt: "2099-01-01T00:00:00Z")
        try index.validate()
        #expect(index.matches(version: "27.3", build: "26C60") == [exact, upgrade])
        #expect(index.matches(version: "27.3", build: nil) == [general, upgrade])
        #expect(index.matches(version: "27.3", build: "26C61") == [general, upgrade])
        #expect(index.matches(version: "27.3.1", build: "26C60").isEmpty)
        #expect(index.matches(version: "27.2", build: "26C60").isEmpty)
    }

    @Test func disallowsAmbiguityDowngradesAndRollback() throws {
        for rules in [[rule("a"), rule("b")], [rule("a", builds: ["26C60"]), rule("b", builds: ["26C60"])],
                      [rule("a", major: 26)], [rule("a"), rule("a", builds: ["26C60"])]] {
            #expect(throws: BetaProfileError.self) {
                try BetaProfileCatalog(revision: 1, profiles: rules, expiresAt: "2099-01-01T00:00:00Z").validate()
            }
        }
        let current = BetaProfileCatalog(revision: 2, profiles: [], expiresAt: "2099-01-01T00:00:00Z")
        for revision in [1, 2] {
            let old = BetaProfileCatalog(revision: revision, profiles: [rule("test")], expiresAt: current.expiresAt)
            #expect(throws: BetaProfileError.self) { try old.requireSuccessor(of: current) }
        }
        let expired = BetaProfileCatalog(revision: 3, profiles: [], expiresAt: "2000-01-01T00:00:00Z")
        #expect(throws: BetaProfileError.self) { try expired.validate() }
    }

    @Test func rejectsUnexpectedOrUnsignedCatalogs() throws {
        for json in [
            #"{"apiVersion":1,"revision":0,"profiles":[],"unexpected":true}"#,
            #"{"apiVersion":1,"revision":0,"revision":0,"profiles":[]}"#,
            #"{"apiVersion":1,"revision":1,"profiles":[],"expiresAt":"2099-01-01T00:00:00Z"}"#,
            #"{"apiVersion":1,"revision":1,"profiles":[],"expiresAt":"2099-01-01T00:00:00Z","signature":"AQID"}"#
        ] {
            #expect(throws: (any Error).self) { try BetaProfileCatalog.verified(Data(json.utf8)) }
        }
    }

    @Test func exactRemovableTemplateAndOnlyAppleCatalogs() throws {
        let settings = try BetaProfileSettings(targetMajor: 27, audience: audience, catalogFile: filename)
        let xml = try settings.xml()
        #expect(try BetaProfileSettings.validate(xml, targetMajor: 27) == settings)
        #expect(throws: BetaProfileError.self) { try BetaProfileSettings.validate(xml, targetMajor: 26) }
        #expect(throws: BetaProfileError.self) { try rule("a").verify(Data([1])) }
        for file in ["../" + filename, "https://example.com/" + filename, filename + "?q", "index-27seed-..-27.merged-1.sucatalog.gz"] {
            #expect(throws: BetaProfileError.self) { try BetaProfileSettings(targetMajor: 27, audience: audience, catalogFile: file) }
        }
        var payload = try #require(PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any])
        #expect(payload["PayloadRemovalDisallowed"] as? Bool == false)
        payload["PayloadRemovalDisallowed"] = true
        let altered = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        #expect(throws: BetaProfileError.self) { try BetaProfileSettings.validate(altered, targetMajor: 27) }
    }

    @Test func storeNeverTreatsAnEmptyFeedAsPermissionToDownload() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = BetaProfileCatalog(revision: 0, profiles: [], expiresAt: nil)
        let store = BetaProfileStore(directory: folder) { _ in try empty.encoded() } file: { _ in
            Issue.record("Unexpected asset download")
            return Data()
        }
        let bytes = try await store.handle(.catalog(refresh: true))
        #expect(try BetaProfileCatalog.verified(bytes) == empty)
        await #expect(throws: BetaProfileRequestError.stale) {
            try await store.handle(.profile(id: "a", revision: 0, sha384: "../"))
        }
    }
}
