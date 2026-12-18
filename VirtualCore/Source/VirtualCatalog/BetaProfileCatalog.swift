import Foundation
import BuddyFoundation

public enum BetaProfileError: LocalizedError, Sendable {
    case invalid(String)
    case signature
    case expired
    case stale
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .signature: "The beta profile signature or publisher could not be verified."
        case .expired: "The beta profile catalog has expired. Refresh profiles to check for an update."
        case .stale: "The beta profile selection is out of date. Refresh profiles and try again."
        case .unavailable: "Beta profiles are unavailable. Check the host’s internet connection and try again."
        }
    }
}

public struct BetaProfile: CatalogModel {
    public struct Source: Codable, Hashable, Sendable {
        public let min: SoftwareVersion
        public let maxExclusive: SoftwareVersion
        public let builds: [String]?

        public init(min: SoftwareVersion, maxExclusive: SoftwareVersion, builds: [String] = []) {
            self.min = min
            self.maxExclusive = maxExclusive
            self.builds = builds.isEmpty ? nil : builds.sorted()
        }

        func overlaps(_ other: Source) -> Bool {
            guard min < other.maxExclusive, other.min < maxExclusive else { return false }
            switch (builds, other.builds) {
            case (nil, nil): return true
            case let (.some(a), .some(b)): return !Set(a).isDisjoint(with: b)
            default: return false // An exact build takes precedence over a generic range.
            }
        }
    }

    public let id: String
    public let strategy: String
    public let targetMajor: Int
    public let channel: String
    public let source: Source
    public let url: String
    public let size: Int
    public let sha384: String

    public var fileName: String { sha384 + ".mobileconfig" }
    public var name: String { "macOS \(targetMajor) Developer Beta" }
    static let assetRoot = "https://raw.githubusercontent.com/insidegui/VirtualBuddy/main/data/BetaProfiles/"
    public static let maximumSize = 128 * 1024

    public init(id: String, targetMajor: Int, channel: String, source: Source, signedProfile: Data) {
        self.id = id
        self.strategy = "mobileAssetProfile.v1"
        self.targetMajor = targetMajor
        self.channel = channel
        self.source = source
        self.size = signedProfile.count
        self.sha384 = BetaProfileSignature.digest(signedProfile)
        self.url = Self.assetRoot + sha384 + ".mobileconfig"
    }

    func validate() throws {
        guard id.wholeMatch(of: /[a-z0-9][a-z0-9.-]{0,79}/) != nil,
              strategy == "mobileAssetProfile.v1", channel == "devbeta", (14...99).contains(targetMajor),
              source.min.major >= 14, source.min < source.maxExclusive, source.maxExclusive <= SoftwareVersion(major: targetMajor + 1),
              [source.min, source.maxExclusive].allSatisfy({ (0...999).contains($0.minor) && (0...999).contains($0.patch) }),
              (1...Self.maximumSize).contains(size), sha384.wholeMatch(of: /[a-f0-9]{96}/) != nil,
              url == Self.assetRoot + fileName else {
            throw BetaProfileError.invalid("Invalid beta profile rule, version range, or artifact.")
        }
        if let builds = source.builds {
            guard !builds.isEmpty, Set(builds).count == builds.count,
                  builds.allSatisfy({ $0.wholeMatch(of: /[0-9]{2}[A-Z][0-9]{1,6}[a-z]?/) != nil }) else {
                throw BetaProfileError.invalid("Invalid or duplicate guest build.")
            }
        }
    }
}

public struct BetaProfileCatalog: Codable, Sendable, Equatable {
    public let apiVersion: Int
    public let revision: Int
    public let profiles: [BetaProfile]
    public let expiresAt: String?
    public var signature: Data?

    public static let maximumSize = 256 * 1024

    public init(revision: Int, profiles: [BetaProfile], expiresAt: String?) {
        apiVersion = 1
        self.revision = revision
        self.profiles = profiles.sorted { $0.id < $1.id }
        self.expiresAt = expiresAt
    }

    public func matches(version: SoftwareVersion, build: String?) -> [BetaProfile] {
        var choices = [Int: BetaProfile]()
        for rule in profiles where version >= rule.source.min && version < rule.source.maxExclusive && version.major <= rule.targetMajor {
            if let builds = rule.source.builds {
                guard let build, builds.contains(build) else { continue }
            } else if choices[rule.targetMajor] != nil {
                continue
            }
            choices[rule.targetMajor] = rule
        }
        return choices.values.sorted { $0.targetMajor < $1.targetMajor }
    }

    public func validate(now: Date = Date(), allowExpired: Bool = false) throws {
        guard apiVersion == 1, (0...9_007_199_254_740_991).contains(revision), profiles.count <= 256,
              Set(profiles.map(\.id)).count == profiles.count else {
            throw BetaProfileError.invalid("Invalid beta profile catalog version, revision, or duplicate ID.")
        }
        if revision == 0 {
            guard profiles.isEmpty, expiresAt == nil, signature == nil else { throw BetaProfileError.signature }
            return
        }
        guard let expiresAt, let expiry = ISO8601DateFormatter().date(from: expiresAt),
              ISO8601DateFormatter().string(from: expiry) == expiresAt else {
            throw BetaProfileError.invalid("Use a UTC expiration date such as 2027-03-01T00:00:00Z.")
        }
        guard allowExpired || expiry > now else { throw BetaProfileError.expired }
        for (index, rule) in profiles.enumerated() {
            try rule.validate()
            if let other = profiles.prefix(index).first(where: {
                $0.targetMajor == rule.targetMajor && $0.channel == rule.channel && $0.source.overlaps(rule.source)
            }) {
                throw BetaProfileError.invalid("Ambiguous beta profile rules \(other.id) and \(rule.id).")
            }
        }
    }

    public func requireSuccessor(of previous: Self) throws {
        guard revision > previous.revision || self == previous else { throw BetaProfileError.stale }
    }

    // The signed schema contains only ASCII strings, exact integers and fixed ASCII
    // field names. Its compact sorted representation is stable across JSON transports.
    public func encoded(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        return try encoder.encode(self)
    }

    public func signingContent() throws -> Data {
        var unsigned = self
        unsigned.signature = nil
        return try unsigned.encoded()
    }

    public static func verified(_ data: Data, allowExpired: Bool = false, development: Bool = false, replacing cached: Data? = nil) throws -> Self {
        let catalog = try decode(data, allowExpired: allowExpired, development: development)
        if catalog.revision > 0 {
            guard let signature = catalog.signature else { throw BetaProfileError.signature }
            try BetaProfileSignature.verify(signature, detached: catalog.signingContent())
        }
        if let cached, cached != data {
            // A previous signer may have expired. Use the cache only to reject rollbacks.
            // Only the independently verified incoming catalog can authorize a download.
            try catalog.requireSuccessor(of: decode(cached, allowExpired: true, development: false))
        }
        return catalog
    }

    private static func decode(_ data: Data, allowExpired: Bool, development: Bool) throws -> Self {
        guard data.count <= maximumSize else { throw BetaProfileError.invalid("Beta profile catalog is too large.") }
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        try catalog.validate(allowExpired: allowExpired)
        var object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #if DEBUG
        if development, object?["isDevelopmentDummy"] as? Bool == true {
            object?.removeValue(forKey: "isDevelopmentDummy")
        }
        #endif
        // Reject fields ignored by Codable, including accidental use of a restore catalog.
        let expected = try JSONSerialization.jsonObject(with: catalog.encoded()) as? NSDictionary
        guard let object, let expected, expected.isEqual(to: object), !hasDuplicateKeys(data) else {
            throw BetaProfileError.invalid("Unexpected or repeated beta catalog fields.")
        }
        return catalog
    }

    // Foundation merges duplicate keys. Count member separators in the original JSON
    // and in the decoded object to detect duplicates, including escaped spellings.
    private static func hasDuplicateKeys(_ data: Data) -> Bool {
        func count(_ json: Data) -> Int {
            var inString = false, escape = false, keys = 0
            for byte in json {
                if escape { escape = false }
                else if byte == 92 { escape = true }
                else if byte == 34 { inString.toggle() }
                else if !inString && byte == 58 { keys += 1 }
            }
            return keys
        }
        guard let decoded = try? JSONSerialization.jsonObject(with: data),
              let encoded = try? JSONSerialization.data(withJSONObject: decoded) else { return true }
        return count(data) != count(encoded)
    }
}
