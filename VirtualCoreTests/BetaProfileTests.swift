import Foundation
import Security
import Testing
import VirtualWormhole
@testable import VirtualCore

struct BetaProfileTests {
    let audience = "621ba5ab-54b6-4a71-891a-425ac0ce4551"
    let filename = "index-27seed-27-26-15-mountainlion-lion.merged-1.sucatalog.gz"

    private var dataFolder: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "data")
    }

    @Test func publisherRequiresDeveloperIDChainAndExactTeam() throws {
        let bytes = try Data(contentsOf: dataFolder.appending(path: "beta_profiles_v1.json"))
        let catalog = try BetaProfileCatalog.verified(bytes, allowExpired: true)
        guard let rule = catalog.profiles.first else { return }
        let cms = try Data(contentsOf: dataFolder.appending(path: "BetaProfiles/" + rule.fileName))
        var decoder: CMSDecoder?
        try #require(CMSDecoderCreate(&decoder) == errSecSuccess)
        let message = try #require(decoder)
        let result = cms.withUnsafeBytes { CMSDecoderUpdateMessage(message, $0.baseAddress!, $0.count) }
        try #require(result == errSecSuccess)
        try #require(CMSDecoderFinalizeMessage(message) == errSecSuccess)
        var status = CMSSignerStatus.unsigned
        var trust: SecTrust?
        try #require(CMSDecoderCopySignerStatus(message, 0, SecPolicyCreateBasicX509(), false, &status, &trust, nil) == errSecSuccess)
        let signer = try #require(trust)
        try #require(SecTrustSetNetworkFetchAllowed(signer, false) == errSecSuccess)
        try #require(SecTrustEvaluateWithError(signer, nil))
        let chain = try #require(SecTrustCopyCertificateChain(signer) as? [SecCertificate])
        try #require(chain.count >= 3)
        let team = "8C7439RJLG"
        #expect(BetaProfileSignature.matchesDeveloperID(chain, teamID: team))
        #expect(!BetaProfileSignature.matchesDeveloperID(chain, teamID: "8C7439RJLA"))
        #expect(!BetaProfileSignature.matchesDeveloperID([chain[0], chain[0], chain[2]], teamID: team))
        #expect(!BetaProfileSignature.matchesDeveloperID([chain[0], chain[1], chain[1]], teamID: team))

        // The team and certificate class alone cannot authorize a broken signature.
        var altered = SecCertificateCopyData(chain[0]) as Data
        altered[altered.count - 1] ^= 1
        let invalid = try #require(SecCertificateCreateWithData(nil, altered as CFData))
        var changedChain = chain
        changedChain[0] = invalid
        #expect(BetaProfileSignature.matchesDeveloperID(changedChain, teamID: team))
        #expect(throws: BetaProfileError.self) { try BetaProfileSignature.validateSigningCertificate(invalid) }
    }

    @Test func retiredSignerCannotAuthorizeDownloadsOrBlockNewerCatalog() async throws {
        let bytes = try Data(contentsOf: dataFolder.appending(path: "beta_profiles_v1.json"))
        let current = try BetaProfileCatalog.verified(bytes, allowExpired: true)
        guard current.revision > 1 else { return }
        func unverifiable(_ revision: Int) throws -> Data {
            var old = BetaProfileCatalog(revision: revision, profiles: current.profiles, expiresAt: "2099-01-01T00:00:00Z")
            old.signature = Data([1])
            return try old.encoded()
        }
        let old = try unverifiable(current.revision - 1)
        #expect(try BetaProfileCatalog.verified(bytes, allowExpired: true, replacing: old) == current)
        for revision in [current.revision, current.revision + 1] {
            let previous = try unverifiable(revision)
            #expect(throws: BetaProfileError.self) {
                try BetaProfileCatalog.verified(bytes, allowExpired: true, replacing: previous)
            }
        }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cache = folder.appending(path: "index.json")
        try old.write(to: cache)
        let offline = BetaProfileStore(directory: folder) { _ in throw URLError(.notConnectedToInternet) } file: { _ in Data() }
        await #expect(throws: BetaProfileRequestError.invalid) { try await offline.handle(.catalog(refresh: true)) }
        if let expiry = current.expiresAt.flatMap({ ISO8601DateFormatter().date(from: $0) }), expiry > Date() {
            let online = BetaProfileStore(directory: folder) { _ in bytes } file: { _ in Data() }
            _ = try await online.handle(.catalog(refresh: true))
            #expect(try BetaProfileCatalog.verified(Data(contentsOf: cache)) == current)
        }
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
