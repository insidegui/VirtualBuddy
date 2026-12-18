import ArgumentParser
import BuddyFoundation
import CryptoKit
import Foundation
import Security
import VirtualCore

extension CatalogCommand {
    struct BetaProfileCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "betaprofile",
            abstract: "Publish signed macOS beta profiles to the dedicated beta profile catalog.",
            subcommands: [Add.self, Verify.self, Remove.self, Renew.self]
        )

        struct PublishingOptions: ParsableArguments {
            @Option(name: .shortAndLong, help: "Existing beta_profiles_v1.json file.")
            var output: String

            @Option(help: "SHA-256 fingerprint selecting a Developer ID Application certificate for the publishing team in Keychain.")
            var identity: String

            @Option(help: "UTC catalog expiration, e.g. 2027-03-01T00:00:00Z.")
            var expiresAt: String

            fileprivate func update(_ change: (inout [BetaProfile], ProfileSigner) throws -> (BetaProfile, Data)?) throws {
                let file = try ProfileRepository(output)
                let lock = open(file.directory.path, O_RDONLY)
                guard lock >= 0 else { throw ValidationError("Cannot open the catalog directory.") }
                defer { close(lock) }
                guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw ValidationError("Another publisher is updating this catalog.") }
                let previous = try file.read(allowExpired: true)
                let signer = try ProfileSigner(fingerprint: identity)
                var rules = previous.profiles
                let artifact = try change(&rules, signer)
                var next = BetaProfileCatalog(revision: previous.revision + 1, profiles: rules, expiresAt: expiresAt)
                try next.validate()
                next.signature = try signer.sign(next.signingContent(), detached: true)
                let encoded = try next.encoded(pretty: true) + Data([10])
                guard try BetaProfileCatalog.verified(encoded) == next else { throw BetaProfileError.signature }
                try file.publish(next, encoded: encoded, artifact: artifact)
                print("Registered revision \(next.revision) at \(file.index.path). Expires \(expiresAt).")
            }
        }

        struct Add: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Generate, sign, verify, and register a removable profile.")
            @OptionGroup var publication: PublishingOptions
            @Option(help: "Unique rule identifier.") var id: String
            @Option(help: "Target macOS major version.") var targetMajor: Int
            @Option(help: "Beta channel (devbeta).") var channel: String
            @Option(help: "First supported guest version. Defaults to the start of the target major. Set an earlier version to offer an upgrade.")
            var minGuest: String?
            @Option(help: "First excluded guest version. Defaults to the start of the next major.")
            var maxGuestExclusive: String?
            @Option(help: "Override the general rule for this exact guest build. Repeat for multiple builds. Omit to cover all builds in the range.")
            var build: [String] = []
            @Option(help: "MobileAsset audience UUID.") var audience: String
            @Option(help: "Apple software update catalog filename.") var catalogFile: String
            @Flag(name: .shortAndLong, help: "Replace a rule with the same ID.") var force = false

            func run() throws {
                func parse(_ text: String) throws -> SoftwareVersion {
                    guard text.wholeMatch(of: /[0-9]{1,2}(?:\.[0-9]{1,3}){0,2}/) != nil,
                          let version = SoftwareVersion(string: text) else { throw ValidationError("Invalid guest version \(text).") }
                    return version
                }
                let settings = try BetaProfileSettings(targetMajor: targetMajor, audience: audience, catalogFile: catalogFile)
                let source = try BetaProfile.Source(
                    min: minGuest.map(parse) ?? SoftwareVersion(major: settings.targetMajor),
                    maxExclusive: maxGuestExclusive.map(parse) ?? SoftwareVersion(major: settings.targetMajor + 1),
                    builds: build
                )
                let xml = try settings.xml()
                try publication.update { rules, signer in
                    if let index = rules.firstIndex(where: { $0.id == id }) {
                        guard force else { throw ValidationError("Rule \(id) already exists. Use --force to replace it.") }
                        rules.remove(at: index)
                    }
                    func entry(_ bytes: Data) -> BetaProfile {
                        BetaProfile(id: id, targetMajor: targetMajor, channel: channel, source: source, signedProfile: bytes)
                    }
                    // Check eligibility and overlap before requesting access to the private key.
                    try BetaProfileCatalog(revision: 1, profiles: rules + [entry(xml)], expiresAt: publication.expiresAt).validate()
                    let signed = try signer.sign(xml, detached: false)
                    let rule = entry(signed)
                    guard try rule.verify(signed) == settings else { throw BetaProfileError.signature }
                    rules.append(rule)
                    return (rule, signed)
                }
            }
        }

        struct Verify: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Verify a catalog and every referenced local file without a private key.")
            @Option(name: .shortAndLong, help: "Existing beta_profiles_v1.json file.") var output: String

            func run() throws {
                let file = try ProfileRepository(output)
                let catalog = try file.read(allowExpired: false)
                if let expiresAt = catalog.expiresAt, let expiry = ISO8601DateFormatter().date(from: expiresAt) {
                    print("Verified publisher \(BetaProfileSignature.publisher). Expires \(expiresAt).")
                    if expiry.timeIntervalSinceNow < 14 * 86400 { print("Warning: renew this catalog within 14 days.") }
                }
                try file.verifyFiles(catalog)
                print("Verified revision \(catalog.revision) with \(catalog.profiles.count) rules.")
            }
        }

        struct Remove: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Withdraw a rule without deleting its immutable artifact.")
            @OptionGroup var publication: PublishingOptions
            @Option(help: "Rule to withdraw.") var id: String

            func run() throws {
                try publication.update { rules, _ in
                    guard let index = rules.firstIndex(where: { $0.id == id }) else { throw ValidationError("Unknown rule \(id).") }
                    rules.remove(at: index)
                    return nil
                }
            }
        }

        struct Renew: ParsableCommand {
            static let configuration = CommandConfiguration(abstract: "Re-sign the catalog without changing profile files.")
            @OptionGroup var publication: PublishingOptions
            func run() throws { try publication.update { _, _ in nil } }
        }
    }
}

private struct ProfileRepository {
    let index: URL
    var directory: URL { index.deletingLastPathComponent() }
    var artifacts: URL { directory.appending(path: "BetaProfiles", directoryHint: .isDirectory) }

    init(_ path: String) throws {
        index = try path.resolvedURL.ensureExistingFile()
    }

    func read(allowExpired: Bool) throws -> BetaProfileCatalog {
        try BetaProfileCatalog.verified(Data(contentsOf: index), allowExpired: allowExpired)
    }

    func verifyFiles(_ catalog: BetaProfileCatalog) throws {
        for rule in catalog.profiles {
            let url = artifacts.appending(path: rule.fileName)
            let settings = try rule.verify(Data(contentsOf: url))
            let builds = rule.source.builds?.joined(separator: ", ") ?? "all builds"
            print("\(rule.id)  \(rule.source.min)..<\(rule.source.maxExclusive) (\(builds))  \(rule.name)")
            print("  \(settings.audience)  \(settings.catalogFile)")
            print("  \(url.path)  SHA-384 \(rule.sha384)")
        }
    }

    func publish(_ catalog: BetaProfileCatalog, encoded: Data, artifact: (BetaProfile, Data)?) throws {
        var created: URL?
        do {
            if let (rule, bytes) = artifact {
                try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
                let url = artifacts.appending(path: rule.fileName)
                if FileManager.default.fileExists(atPath: url.path) {
                    guard try Data(contentsOf: url) == bytes else { throw BetaProfileError.signature }
                } else {
                    let staging = artifacts.appending(path: UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    try bytes.write(to: staging, options: .withoutOverwriting)
                    try FileManager.default.moveItem(at: staging, to: url)
                    created = url
                }
            }
            try verifyFiles(catalog)
            try encoded.write(to: index, options: .atomic)
        } catch {
            if let created { try? FileManager.default.removeItem(at: created) }
            throw error
        }
    }
}

private struct ProfileSigner {
    private let identity: SecIdentity

    init(fingerprint: String) throws {
        guard fingerprint.wholeMatch(of: /[a-fA-F0-9]{64}/) != nil else {
            throw ValidationError("Select a Keychain identity by its 64-digit SHA-256 certificate fingerprint.")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        try Self.check(SecItemCopyMatching(query as CFDictionary, &result))
        let matches = (result as? [SecIdentity] ?? []).filter { item in
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(item, &certificate) == errSecSuccess, let certificate else { return false }
            let digest = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            return digest.map { String(format: "%02X", $0) }.joined() == fingerprint.uppercased()
        }
        guard matches.count == 1, let selected = matches.first else {
            throw ValidationError("Expected exactly one matching Keychain identity with a private key.")
        }
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(selected, &certificate) == errSecSuccess, let certificate else {
            throw BetaProfileError.signature
        }
        try BetaProfileSignature.validateSigningCertificate(certificate)
        identity = selected
        print("Signing with \(BetaProfileSignature.publisher) [SHA-256 \(fingerprint.uppercased())]")
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw ValidationError(SecCopyErrorMessageString(status, nil) as String? ?? "Signing failed (\(status)).")
        }
    }

    func sign(_ content: Data, detached: Bool) throws -> Data {
        var encoder: CMSEncoder?
        try Self.check(CMSEncoderCreate(&encoder))
        guard let encoder, !content.isEmpty else { throw BetaProfileError.signature }
        try Self.check(CMSEncoderSetSignerAlgorithm(encoder, kCMSEncoderDigestAlgorithmSHA256))
        try Self.check(CMSEncoderAddSigners(encoder, identity))
        try Self.check(CMSEncoderSetHasDetachedContent(encoder, detached))
        try Self.check(content.withUnsafeBytes { CMSEncoderUpdateContent(encoder, $0.baseAddress!, $0.count) })
        var cms: CFData?
        try Self.check(CMSEncoderCopyEncodedContent(encoder, &cms))
        guard let cms else { throw BetaProfileError.signature }
        return cms as Data
    }
}
