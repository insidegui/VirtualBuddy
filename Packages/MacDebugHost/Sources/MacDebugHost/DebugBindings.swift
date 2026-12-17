import CryptoKit
import Foundation
import MacDebugProtocol
import Security

/// A scheme the developer created in the host app for one destination.
/// Creating the scheme is the developer's approval for runs that carry its identifier.
public struct DebugBinding: Codable, Equatable, Sendable {
    public let id: UUID
    public let destination: UUID
    public let target: String
    /// Manual approvals follow the scheme across moves. Automated approvals
    /// allow renaming within the original personal schemes directory.
    public let scheme: URL

    /// Absent on manually approved schemes, including all legacy approvals.
    public let automatedSource: String?

    public init(id: UUID, destination: UUID, target: String, scheme: URL, automatedSource: String? = nil) {
        self.automatedSource = automatedSource
        self.id = id
        self.destination = destination
        self.target = target
        self.scheme = scheme
    }
}

/// The broker starts runs only for bindings found here, and takes the destination
/// from the stored record instead of from the process that requested the run.
public protocol DebugBindingStore: Sendable {
    func register(_ binding: DebugBinding) throws
    func binding(for id: UUID) throws -> DebugBinding?
}

/// Stores each binding in the login Keychain with an authentication code. Another
/// process running as the same user can add Keychain items, but it cannot read the
/// app's authentication key without the user's permission, so it cannot forge a record.
public final class KeychainDebugBindingStore: DebugBindingStore {
    private struct Record: Codable {
        /// Names the layout of the binding and of the authenticated payload.
        /// A record with another version is not an approval.
        var version = Record.currentVersion
        let binding: DebugBinding
        let code: Data

        static let currentVersion = 1
    }

    private let service: String
    private static let keyAccount = "authentication-key"

    public init(service: String) { self.service = service }

    public func register(_ binding: DebugBinding) throws {
        let record = Record(binding: binding, code: Data(HMAC<SHA256>.authenticationCode(for: Self.payload(binding), using: try key())))
        try write(JSONEncoder().encode(record), account: binding.id.uuidString)
    }

    public func binding(for id: UUID) throws -> DebugBinding? {
        guard let data = try read(account: id.uuidString),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == Record.currentVersion, record.binding.id == id,
              HMAC<SHA256>.isValidAuthenticationCode(record.code, authenticating: Self.payload(record.binding), using: try key()) else {
            return nil
        }
        return record.binding
    }

    /// The schemes the developer created for a destination, wherever they are now.
    /// A scheme that was deleted in Xcode is still found, as the app is not told about that.
    public func bindings(forDestination destination: UUID) throws -> [DebugBinding] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)

        // Each record is read through binding(for:), so that a forged one is not taken for a scheme.
        return try (result as? [[String: Any]] ?? [])
            .compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) }
            .compactMap { try binding(for: $0) }
            .filter { $0.destination == destination }
    }

    private static func payload(_ binding: DebugBinding) -> Data {
        // The scheme location goes last because it is the only field that can contain a newline.
        // Domain separate automated approvals. Preserve manual approvals byte for byte.
        let version = binding.automatedSource.map { "automation-v1:" + Data($0.utf8).base64EncodedString() }
        return Data([version ?? String(Record.currentVersion), binding.id.uuidString, binding.destination.uuidString, binding.target,
              binding.scheme.path].joined(separator: "\n").utf8)
    }

    private func key() throws -> SymmetricKey {
        if let data = try read(account: Self.keyAccount), data.count == SHA256.byteCount { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        try write(key.withUnsafeBytes { Data($0) }, account: Self.keyAccount)
        return key
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private func read(account: String) throws -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    /// Replaces any existing item so the new one carries this app's access control,
    /// including when another process created an item with the same name first.
    private func write(_ data: Data, account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
        var attributes = query(account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrLabel as String] = "Xcode debugging scheme approval"
        try check(SecItemAdd(attributes as CFDictionary, nil))
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw MacDebugError(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status).")
        }
    }
}
