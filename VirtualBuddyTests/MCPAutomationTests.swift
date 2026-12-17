import Foundation
import Testing
@testable import VirtualBuddy
@testable import VirtualCore

@MainActor
struct MCPAutomationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "MCPAutomationTests.\(UUID().uuidString)"

    private func withLibrary(
        duplicate: Bool = false,
        body: (MCPControlServer, VMInteractionService, VBVirtualMachine, VBVirtualMachine) async throws -> Void
    ) async throws {
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let first = try VBVirtualMachine(bundleURL: root.appendingPathComponent("Allowed.vbvm"), isNewInstall: true)
        try first.saveMetadata()
        // A name-first lookup of the UUID would incorrectly resolve this other VM.
        let second = try VBVirtualMachine(bundleURL: root.appendingPathComponent("\(first.uuid).vbvm"), isNewInstall: true)
        try second.saveMetadata()
        if duplicate { try FileManager.default.copyItem(at: first.bundleURL, to: root.appendingPathComponent("Copy.vbvm")) }
        let settings = VBSettingsContainer(with: try #require(UserDefaults(suiteName: suite)))
        settings.settings.libraryURL = root
        let library = VMLibraryController(settingsContainer: settings)
        let security = SecuritySettingsSession(storage: .inMemory()) { _ in }
        try await security.unlock()
        try security.setAccess(.view, for: AutomationIdentity(first))
        let automation = VMAutomationService(library: library, sessionManager: .shared)
        let service = VMInteractionService(automation: automation, security: security)
        let server = MCPControlServer(interaction: service, enabled: { true })
        try await body(server, service, first, second)
    }

    @Test func discoveryIsFilteredAndNeverResolvesUUIDsAsNames() async throws {
        try await withLibrary { server, service, allowed, other in
            let (reply, _) = try await server.handle(.init(action: .list))
            guard case .machines(let list) = reply else { Issue.record("Expected list" as Comment); return }
            #expect(list.map(\.uuid) == [allowed.uuid])
            let description = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
            #expect(!description.contains(self.root.path))
            #expect(!description.contains(other.uuid.uuidString))
            let (status, _) = try await server.handle(.init(vm: allowed.uuid, action: .status))
            guard case .status(let vm) = status else { Issue.record("Expected status" as Comment); return }
            #expect(vm.name == allowed.name)
            #expect(vm.access == "view")
            #expect(!vm.displayReady)
            #expect(try await self.denied(server, .init(vm: other.uuid, action: .status)))
            #expect(try await self.denied(server, .init(action: .status)))
            let (pinned, _) = try await server.handle(.init(vm: other.uuid, action: .list))
            guard case .machines(let filtered) = pinned else { Issue.record("Expected list" as Comment); return }
            #expect(filtered.isEmpty)
            var incompatible = AutomationRequest(action: .list)
            incompatible.version += 1
            #expect(try await self.denied(server, incompatible))
            let disabled = MCPControlServer(interaction: service, enabled: { false })
            #expect(try await self.denied(disabled, .init(action: .list)))
        }
    }

    private func denied(_ server: MCPControlServer, _ request: AutomationRequest) async throws -> Bool {
        do {
            _ = try await server.handle(request)
            return false
        } catch is AutomationFailure {
            return true
        }
    }

    @Test func viewControlAndRevocationApplyToBothInterfaces() async throws {
        try await withLibrary { server, service, vm, _ in
            let key = VMInput.key("return")
            let screenshot = ControlRequest(command: .screenshot(vm: vm.name))
            let input = ControlRequest(command: .input(vm: vm.name, action: key))
            #expect(service.permits(screenshot))
            #expect(!service.permits(input))
            for action in [AutomationRequest.Action.start, .shutdown, .pause, .resume, .input(key, geometry: nil)] {
                #expect(action.permission == .control)
                #expect(try await self.denied(server, .init(vm: vm.uuid, action: action)))
            }
            try service.security.setAccess(.control, for: AutomationIdentity(vm))
            #expect(service.permits(input))
            let identity = try AutomationIdentity(vm)
            service.security.lock()
            service.security.pauseAutomation(for: identity)
            #expect(!service.permits(screenshot))
            #expect(!service.permits(input))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .status)))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .resume)))
            let (reply, _) = try await server.handle(.init(action: .list))
            guard case .machines(let paused) = reply else { Issue.record("Expected list" as Comment); return }
            #expect(paused.isEmpty)
            try service.security.resumeAutomation(for: identity)
            #expect(service.permits(screenshot))
            #expect(service.permits(input))
            #expect(try await !self.denied(server, .init(vm: vm.uuid, action: .status)))
        }
    }

    @Test func onlyAuthorizedRequestsAppearInTheTargetMachineHistory() async throws {
        try await withLibrary { server, service, vm, hidden in
            let identity = try AutomationIdentity(vm)
            let other = try AutomationIdentity(hidden)
            _ = try await server.handle(.init(action: .list, clientName: "Test Client"))
            _ = try await server.handle(.init(vm: vm.uuid, action: .status))
            let request = AutomationRequest(vm: vm.uuid, action: .input(.type("sensitive"), geometry: nil), clientName: "Test Client")
            #expect(try await self.denied(server, request))
            #expect(service.security.recentAutomationRequests(for: identity).count == 2)
            try service.security.setAccess(.control, for: identity)
            // The VM is stopped. Authorized requests are recorded even when the guest can't act.
            await #expect(throws: AutomationFailure.self) { try await server.handle(request) }
            await #expect(throws: ControlError.self) { try await service.capture(vm) }
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.screenshot, .type, .status, .list])
            #expect(history.map(\.source) == [.commandLine, .mcp(clientName: "Test Client"), .mcp(clientName: nil), .mcp(clientName: "Test Client")])
            #expect(service.security.recentAutomationRequests(for: other).isEmpty)
        }
    }

    @Test func duplicateIdentifierBlocksEvenTheApprovedOriginal() async throws {
        try await withLibrary(duplicate: true) { server, service, vm, _ in
            #expect(!service.permits(.init(command: .screenshot(vm: vm.name))))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .status)))
            let (reply, _) = try await server.handle(.init(action: .list))
            guard case .machines(let list) = reply else { Issue.record("Expected list" as Comment); return }
            #expect(list.isEmpty)
        }
    }

    @Test func screenshotsAndGesturesShareTheSameCoordinateSpace() throws {
        let display = CGSize(width: 3024, height: 1660)
        let image = DisplayGeometry.scaledSize(display)
        #expect(image == CGSize(width: 1600, height: 878))
        #expect(DisplayGeometry.scaledSize(.init(width: 800, height: 600)) == .init(width: 800, height: 600))
        let drag = VMInput.drag(from: .init(x: 0, y: 0), to: .init(x: 1599, y: 877))
        guard case .drag(let start, let end) = try drag.rescaled(from: image, to: display) else {
            Issue.record("Expected a drag" as Comment)
            return
        }
        #expect(start.x == 0 && start.y == 0)
        #expect(end.x == 3023 && end.y == 1659)
        let outside = VMInput.click(.init(x: 1600, y: 0), button: .left, count: 1, modifiers: [])
        #expect(throws: ControlError.self) { try outside.rescaled(from: image, to: display) }
    }

    @Test func onlyTheSignedHelperCanServeAsTheMCPPeer() throws {
        guard #available(macOS 15, *) else { return }
        try VBCtl.MCP.verifyHelper(at: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/VirtualBuddyMCP"))
        #expect(throws: POSIXError.self) { try VBCtl.MCP.verifyHelper(at: Bundle.main.bundleURL) }
    }
}
