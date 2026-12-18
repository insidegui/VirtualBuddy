import Foundation
import Security
import CryptoKit

public enum BetaProfileSignature {
    public static let publisher = "Developer ID Application: Buddy Software LTDA (8C7439RJLG)"
    public static let fingerprint = "4A3AB87D27D9AEA33383BC0C709174472D16056332E8C6F2D61E85F88A8C2AC4"

    public static func matches(_ certificate: SecCertificate) -> Bool {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02X", $0) }.joined() == fingerprint
    }

    static func digest(_ data: Data) -> String {
        SHA384.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func verify(_ cms: Data, detached: Data? = nil) throws -> Data {
        var decoder: CMSDecoder?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder, !cms.isEmpty,
              cms.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess else { throw BetaProfileError.signature }
        var count = 0
        var payload: CFData?
        guard CMSDecoderGetNumSigners(decoder, &count) == errSecSuccess, count == 1,
              CMSDecoderCopyContent(decoder, &payload) == errSecSuccess else { throw BetaProfileError.signature }
        if let detached {
            guard (payload as Data?)?.isEmpty != false,
                  CMSDecoderSetDetachedContent(decoder, detached as CFData) == errSecSuccess else {
                throw BetaProfileError.signature
            }
        } else if payload == nil {
            throw BetaProfileError.signature
        }

        var status = CMSSignerStatus.unsigned
        var trust: SecTrust?
        var signer: SecCertificate?
        guard CMSDecoderCopySignerStatus(decoder, 0, SecPolicyCreateBasicX509(), false, &status, &trust, nil) == errSecSuccess,
              status == .valid, let trust,
              CMSDecoderCopySignerCert(decoder, 0, &signer) == errSecSuccess,
              let signer, matches(signer),
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { throw BetaProfileError.signature }
        return payload as Data? ?? Data()
    }
}

public struct BetaProfileSettings: Equatable, Sendable {
    public let audience: String
    public let catalogFile: String
    public let targetMajor: Int
    public static let identifier = "codes.rambo.VirtualBuddyGuest.beta-updates"
    public static let name = "VirtualBuddy — macOS Beta Updates"
    static let catalogBase = "https://swscan.apple.com/content/catalogs/others/"
    static let audienceKey = "MobileAssetAssetAudience"
    static let serverKey = "MobileAssetServerURL-com.apple.MobileAsset.SoftwareUpdate"

    public init(targetMajor: Int, audience: String, catalogFile: String) throws {
        guard (14...99).contains(targetMajor), UUID(uuidString: audience) != nil,
              catalogFile.utf8.count <= 256, catalogFile.hasPrefix("index-\(targetMajor)seed-"),
              catalogFile.wholeMatch(of: /index-[0-9]{2}seed-[a-z0-9]+(?:[.-][a-z0-9]+)*\.merged-1\.sucatalog\.gz/) != nil else {
            throw BetaProfileError.invalid("Expected an audience UUID and an Apple Developer Beta catalog filename for the selected macOS version.")
        }
        self.targetMajor = targetMajor
        self.audience = audience.lowercased()
        self.catalogFile = catalogFile
    }

    public func xml() throws -> Data {
        let values = [Self.audienceKey: audience, Self.serverKey: Self.catalogBase + catalogFile]
        let payload: [String: Any] = [
            "PayloadType": "com.apple.ManagedClient.preferences",
            "PayloadVersion": 1,
            "PayloadIdentifier": Self.identifier + ".preferences",
            "PayloadUUID": "86AD419B-48B8-461F-89C5-B0AF6A4C283B",
            "PayloadContent": ["com.apple.MobileAsset": ["Forced": [["mcx_preference_settings": values]]]]
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": Self.identifier,
            "PayloadUUID": "89E11013-8BA3-452A-B35C-D5A62DC64826",
            "PayloadScope": "System",
            "PayloadDisplayName": Self.name,
            "PayloadOrganization": "Buddy Software LTDA",
            "PayloadDescription": "Checks for macOS \(targetMajor) Developer Beta updates for all users of this virtual machine. Remove this profile in Device Management to stop checking for these betas.",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [payload]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    static func validate(_ xml: Data, targetMajor: Int) throws -> Self {
        typealias Dictionary = [String: Any]
        guard let root = try PropertyListSerialization.propertyList(from: xml, format: nil) as? Dictionary,
              let payload = (root["PayloadContent"] as? [Dictionary])?.first,
              let content = payload["PayloadContent"] as? Dictionary,
              let domain = content["com.apple.MobileAsset"] as? Dictionary,
              let forced = (domain["Forced"] as? [Dictionary])?.first,
              let settings = forced["mcx_preference_settings"] as? [String: String],
              let audience = settings[audienceKey], let url = settings[serverKey], url.hasPrefix(catalogBase) else {
            throw BetaProfileError.invalid("Unexpected managed settings in the beta profile.")
        }
        let result = try Self(targetMajor: targetMajor, audience: audience, catalogFile: String(url.dropFirst(catalogBase.count)))
        // Only the exact publisher template is allowed, including types, identifiers and removability.
        guard try result.xml() == xml else { throw BetaProfileError.invalid("Unrecognized beta profile content.") }
        return result
    }
}

public extension BetaProfile {
    @discardableResult
    func verify(_ data: Data) throws -> BetaProfileSettings {
        try validate()
        guard size == data.count, BetaProfileSignature.digest(data) == sha384 else {
            throw BetaProfileError.invalid("The downloaded beta profile does not match the catalog.")
        }
        return try BetaProfileSettings.validate(BetaProfileSignature.verify(data), targetMajor: targetMajor)
    }
}
