import Foundation
import MacDebugProtocol
import Security
import Testing
@testable import MacDebugHost

final class MemoryBindingStore: DebugBindingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var bindings: [UUID: DebugBinding] = [:]

    func register(_ binding: DebugBinding) { lock.withLock { bindings[binding.id] = binding } }
    func binding(for id: UUID) -> DebugBinding? { lock.withLock { bindings[id] } }
}

struct DebugBindingTests {
    private func request(binding: UUID, product: String, executable: String, developer: String = "file:///Applications/Xcode.app/Contents/Developer") throws -> DebugBuildRequest {
        let json = ["binding": binding.uuidString, "product": product, "executable": executable, "developer": developer,
                    "automaticSigning": false, "options": ["arguments": [String](), "environment": [String: String]()]] as [String: Any]
        return try JSONDecoder().decode(DebugBuildRequest.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func aRunUsesTheApprovedDestinationAndLocalAppPaths() throws {
        let binding = DebugBinding(id: UUID(), destination: UUID(), target: "APP", scheme: URL(fileURLWithPath: "/Projects/App.xcodeproj/xcuserdata/App.xcscheme"))
        let app = "file:///Build/Products/Debug/Example.app"
        let build = try DebugBuild(request(binding: binding.id, product: app, executable: app + "/Contents/MacOS/Example"), binding: binding)
        #expect(build.destination == binding.destination)
        #expect(build.product.path == "/Build/Products/Debug/Example.app")

        func rejected(_ product: String, _ executable: String, id: UUID = binding.id, developer: String = "file:///Developer") -> Bool {
            (try? DebugBuild(request(binding: id, product: product, executable: executable, developer: developer), binding: binding)) == nil
        }
        #expect(rejected(app, app + "/Contents/MacOS/Example", id: UUID()))
        #expect(rejected("file:///Users/someone/Documents", "file:///Users/someone/Documents/tool"))
        #expect(rejected(app, "file:///Build/Products/Debug/Other.app/Contents/MacOS/Other"))
        #expect(rejected(app, app + "/Contents/MacOS/../../../Other"))
        #expect(rejected("--keepParent", app + "/Contents/MacOS/Example"))
        #expect(rejected("https://example.com/Example.app", "https://example.com/Example.app/Contents/MacOS/Example"))
        #expect(rejected(app, app + "/Contents/MacOS/Example", developer: "Developer"))
    }

    @Test func schemesAreFoundByTheirDestination() throws {
        let service = "MacDebugHostTests." + UUID().uuidString
        let store = KeychainDebugBindingStore(service: service)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        defer { while SecItemDelete(query as CFDictionary) == errSecSuccess {} }

        let destination = UUID()
        #expect(try store.bindings(forDestination: destination).isEmpty)

        func binding(for destination: UUID, named name: String) -> DebugBinding {
            DebugBinding(id: UUID(), destination: destination, target: "APP", scheme: URL(fileURLWithPath: "/Projects/App.xcodeproj/xcuserdata/\(name).xcscheme"))
        }
        let first = binding(for: destination, named: "First")
        let second = binding(for: destination, named: "Second")
        try store.register(first)
        try store.register(second)
        try store.register(binding(for: UUID(), named: "Other"))

        #expect(Set(try store.bindings(forDestination: destination).map(\.id)) == [first.id, second.id])
        #expect(try store.bindings(forDestination: UUID()).isEmpty)
    }

    @Test func automaticApprovalsRequireTheOriginalContainerAndTarget() throws {
        let binding = DebugBinding(id: UUID(), destination: UUID(), target: "APP",
                                   scheme: URL(fileURLWithPath: "/Projects/App.xcodeproj/xcuserdata/App.xcscheme"),
                                   automatedSource: "App")
        var run = try request(binding: binding.id, product: "file:///Build/App.app", executable: "file:///Build/App.app/Contents/MacOS/App")
        #expect(throws: (any Error).self) { try DebugBuild(run, binding: binding) }
        run.target = binding.target
        run.scheme = URL(fileURLWithPath: "/Projects/Other.xcodeproj/xcuserdata/App.xcscheme")
        #expect(throws: (any Error).self) { try DebugBuild(run, binding: binding) }
        run.scheme = binding.scheme.deletingLastPathComponent().appendingPathComponent("Renamed.xcscheme")
        #expect(try DebugBuild(run, binding: binding).destination == binding.destination)
        run.target = "OTHER"
        #expect(throws: (any Error).self) { try DebugBuild(run, binding: binding) }
    }

    @Test func aForgedKeychainRecordIsNotAnApproval() throws {
        let service = "MacDebugHostTests." + UUID().uuidString
        let store = KeychainDebugBindingStore(service: service)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        defer { while SecItemDelete(query as CFDictionary) == errSecSuccess {} }

        let binding = DebugBinding(id: UUID(), destination: UUID(), target: "APP", scheme: URL(fileURLWithPath: "/Projects/App.xcodeproj/xcuserdata/App.xcscheme"))
        #expect(try store.binding(for: binding.id) == nil)
        try store.register(binding)
        #expect(try store.binding(for: binding.id) == binding)
        #expect(try store.binding(for: UUID()) == nil)

        // Point the stored record at another destination while keeping its authentication code.
        var item = query
        item[kSecAttrAccount as String] = binding.id.uuidString
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        #expect(SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess)
        let stored = try #require(result as? Data)
        var record = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
        var forged = try #require(record["binding"] as? [String: Any])
        forged["destination"] = UUID().uuidString
        record["binding"] = forged
        item[kSecReturnData as String] = nil
        let update = [kSecValueData as String: try JSONSerialization.data(withJSONObject: record)]
        #expect(SecItemUpdate(item as CFDictionary, update as CFDictionary) == errSecSuccess)
        #expect(try store.binding(for: binding.id) == nil)

        // A record in a layout this version does not know is not an approval either.
        try store.register(binding)
        #expect(SecItemCopyMatching(query.merging([kSecAttrAccount as String: binding.id.uuidString, kSecReturnData as String: true]) { $1 } as CFDictionary, &result) == errSecSuccess)
        let current = try #require(result as? Data)
        var newer = try #require(try JSONSerialization.jsonObject(with: current) as? [String: Any])
        #expect(newer["version"] as? Int == 1)
        newer["version"] = 2
        #expect(SecItemUpdate(item as CFDictionary, [kSecValueData as String: try JSONSerialization.data(withJSONObject: newer)] as CFDictionary) == errSecSuccess)
        #expect(try store.binding(for: binding.id) == nil)
    }
}
