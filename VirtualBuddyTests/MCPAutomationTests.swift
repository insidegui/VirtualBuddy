import Foundation
import Testing
@testable import VirtualBuddy
@testable import VirtualCore
@testable import VirtualUI

private extension VMInteractionService {
    var cli: ControlRequestHandler { ControlRequestHandler(interaction: self) }

    func permits(_ request: ControlRequest) -> Bool {
        cli.permissionCheck(for: request)()
    }
}

@MainActor
struct MCPAutomationTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "MCPAutomationTests.\(UUID().uuidString)"

    private func withLibrary(
        duplicate: Bool = false, allowAnyAgent: Bool = true, secondName: String? = nil,
        shareClipboard: Bool = true,
        body: (MCPControlServer, VMInteractionService, VBVirtualMachine, VBVirtualMachine) async throws -> Void
    ) async throws {
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        var first = try VBVirtualMachine(bundleURL: root.appendingPathComponent("Allowed.vbvm"), isNewInstall: true)
        first.configuration.clipboardSharingEnabled = shareClipboard
        try first.saveMetadata()
        // A name-first lookup of the UUID would incorrectly resolve this other VM.
        let second = try VBVirtualMachine(bundleURL: root.appendingPathComponent("\(secondName ?? first.uuid.uuidString).vbvm"), isNewInstall: true)
        try second.saveMetadata()
        if duplicate { try FileManager.default.copyItem(at: first.bundleURL, to: root.appendingPathComponent("Copy.vbvm")) }
        let settings = VBSettingsContainer(with: try #require(UserDefaults(suiteName: suite)))
        settings.settings.libraryURL = root
        let library = VMLibraryController(settingsContainer: settings, reservationRoot: root)
        let security = SecuritySettingsSession(storage: .inMemory()) { _ in }
        try await security.unlock()
        if allowAnyAgent { try security.setAllowsAnyMCPAgent(true) }
        try security.setAccess(.view, for: AutomationIdentity(first))
        let automation = VMAutomationService(library: library, sessionManager: .shared)
        let service = VMInteractionService(automation: automation, security: security)
        let server = MCPControlServer(interaction: service, enabled: { true })
        try await body(server, service, first, second)
    }

    @Test func replyDeliveryStillOccupiesTheVM() async throws {
        try await withLibrary { _, service, first, _ in
            var vm = first
            vm.metadata.installFinished = true
            try Data("model".utf8).write(to: vm.hardwareModelURL)
            try vm.saveMetadata()
            service.automation.library.reload(animated: false)
            let cli = service.cli
            let reserve = ControlRequest(command: .reserve(candidates: [vm.name], base: nil, create: false, ttl: 30, requestID: UUID()))
            try await cli.handle(.init(command: .status(vm: vm.name)), reply: { _ in
                do {
                    try await cli.handle(reserve, report: { _ in })
                    Issue.record("Reservation succeeded during reply delivery" as Comment)
                } catch let error as ControlError {
                    #expect(error.code == .busy)
                }
            }, report: { _ in })
            guard case .reservation(let receipt) = try await cli.handle(reserve, report: { _ in }) else {
                Issue.record("Missing reservation" as Comment)
                return
            }
            try await service.reservations.release(receipt.reservationID, keep: true, trash: nil)
        }
    }

    @Test func reservationsExcludeOtherInterfacesAndResolveTheOwnersExactUUID() async throws {
        try await withLibrary { server, service, first, other in
            var vm = first
            vm.metadata.installFinished = true
            try Data("model".utf8).write(to: vm.hardwareModelURL)
            try vm.saveMetadata()
            service.automation.library.reload(animated: false)
            let cli = service.cli
            let request = ControlRequest(command: .reserve(candidates: [vm.name], base: nil, create: false, ttl: 3600, requestID: UUID()))
            guard case .reservation(let claim) = try await cli.handle(request, report: { _ in }) else {
                Issue.record("Missing reservation" as Comment); return
            }
            let id = claim.reservationID
            #expect(claim.vmUUID == vm.uuid && !claim.created)
            let run = VMRun()
            let authorization = try VMUserActionAuthorization(action: TestUserAction(), vm: vm, identity: AutomationIdentity(vm),
                                                            run: run, security: service.security, timeout: 5)
            try await service.reservations.withOperation(on: vm, reservation: id) { () -> Void in
                #expect(throws: VMReservationError.self) {
                    try authorization.check(in: service.automation.library, currentRun: run)
                }
            }
            for target in [nil, vm.uuid] {
                let (reply, _) = try await server.handle(.init(vm: target, action: .list))
                guard case .machines(let list) = reply else { Issue.record("Expected list" as Comment); return }
                #expect(list.isEmpty)
            }
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .status)))
            let status = try await cli.handle(.init(command: .status(vm: vm.name)), report: { _ in })
            #expect(!(try ControlOutput.json(status)).contains(id.uuidString))
            #expect(!(try ControlOutput.json(status)).contains("recordingToFile"))
            let owned = try await cli.handle(.init(command: .status(vm: vm.uuid.uuidString), reservationID: id), report: { _ in })
            guard case .machine(let detail) = owned else { Issue.record("Expected machine" as Comment); return }
            #expect(detail.machine.uuid == vm.uuid && detail.machine.reserved)
            #expect(detail.recordingToFile == false)
            for reference in [vm.name, vm.bundleURL.path] {
                do {
                    _ = try await cli.handle(.init(command: .guestInfo(vm: reference)), report: { _ in })
                    Issue.record("Competing access succeeded" as Comment)
                } catch let error as ControlError { #expect(error.code == .busy) }
            }
            #expect(throws: VMReservationError.self) { try service.target(other.bundleURL.path, reservation: id) }
            #expect(!service.permits(.init(command: .stop(vm: vm.name, force: false, wait: true, confirm: true), reservationID: id)))
            _ = try await cli.handle(.init(command: .release(keep: false, trash: nil), reservationID: id), report: { _ in })
            #expect(try await !self.denied(server, .init(vm: vm.uuid, action: .status)))
            #expect(throws: VMReservationError.self) { try service.target(vm.name, reservation: id) }
        }
    }

    @Test func unreadableReservationJournalHidesGuestDetailsAcrossInterfaces() async throws {
        try await withLibrary { server, service, first, _ in
            var vm = first
            try vm.recordGuestSystemInformation(.init(osVersion: "27.3"))
            service.automation.library.reload(animated: false)
            let cli = service.cli
            let list = ControlRequest(command: .list(runningOnly: false))
            func summary() async throws -> ControlMachine {
                guard case .machines(let machines) = try await cli.handle(list, report: { _ in }) else {
                    throw Failure("Expected a list of machines")
                }
                return try #require(machines.first { $0.uuid == vm.uuid })
            }
            #expect(try await summary().osVersion == "27.3")
            let store = VMReservationStore(libraryURL: service.automation.library.libraryURL, root: root)
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            let file = store.directory.appendingPathComponent("Claims.plist")
            try Data("damaged".utf8).write(to: file, options: .atomic)

            let hidden = try await summary()
            #expect(hidden.reserved && hidden.reservationExpiresAt == nil && hidden.osVersion == nil)
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .status)))
            await #expect {
                try await cli.handle(.init(command: .guestInfo(vm: vm.name)), report: { _ in })
            } throws: { ($0 as? ControlError)?.code == .invalidState }

            try PropertyListEncoder().encode(VMReservationStore.Journal()).write(to: file, options: .atomic)
            #expect(try await summary().osVersion == "27.3")
            #expect(try await !self.denied(server, .init(vm: vm.uuid, action: .status)))
        }
    }

    @Test func bootedRequiresExactlyOneRegisteredVMAndReservesTheName() async throws {
        try await withLibrary(secondName: "Booted") { _, service, first, second in
            let automation = service.automation
            let library = automation.library
            let handler = service.cli
            let status = ControlRequest(command: .status(vm: "booted"))

            await #expect {
                try await handler.handle(status) { _ in }
            } throws: { ($0 as? ControlError)?.code == .notFound }

            let one = VMInstance(with: try automation.virtualMachine(named: first.name), library: library) { _, _ in }
            library.registerBootedVM(one)
            defer { library.unregisterBootedVM(one) }
            guard case .machine(let detail) = try await handler.handle(status, report: { _ in }) else {
                Issue.record("Expected the booted virtual machine's status" as Comment)
                return
            }
            #expect(detail.machine.uuid == first.uuid)
            #expect(try automation.virtualMachine(matching: "BOOTED").uuid == first.uuid)
            #expect(try automation.virtualMachine(matching: second.uuid.uuidString).uuid == second.uuid)
            #expect(try automation.virtualMachine(matching: second.bundleURL.path).uuid == second.uuid)

            let screenshot = ControlRequest(command: .screenshot(vm: "booted"))
            let check = handler.permissionCheck(for: screenshot)
            #expect(check())

            let two = VMInstance(with: try automation.virtualMachine(named: second.name), library: library) { _, _ in }
            library.registerBootedVM(two)
            defer { library.unregisterBootedVM(two) }
            await #expect {
                try await handler.handle(status) { _ in }
            } throws: { ($0 as? ControlError)?.code == .ambiguous }
            #expect(!service.permits(screenshot))
            #expect(check())
            try service.security.setAccess(.off, for: AutomationIdentity(first))
            #expect(!check())
        }
    }

    @Test func unidentifiedAgentsCannotDiscoverMachinesOrReadStatusByDefault() async throws {
        try await withLibrary(allowAnyAgent: false) { server, service, vm, _ in
            #expect(try await self.denied(server, .init(action: .list)))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .status)))
            let identity = try AutomationIdentity(vm)
            #expect(service.security.recentAutomationRequests(for: identity).isEmpty)
        }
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
            #expect(!vm.guestAppConnected)
            #expect(vm.readiness == .unavailable)
            #expect(vm.readinessSource == nil)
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

    @Test(arguments: [false, true])
    func sameStatusHasDifferentDisclosureAndHistory(shareClipboard: Bool) async throws {
        try await withLibrary(shareClipboard: shareClipboard) { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let payload = try await service.cli.handle(.init(command: .status(vm: vm.name))) { _ in }
            let (reply, _) = try await server.handle(.init(vm: vm.uuid, action: .status))
            guard case .machine(let cli) = payload, case .status(let mcp) = reply else {
                Issue.record("Expected both interfaces to report VM status." as Comment)
                return
            }
            #expect(cli.machine.uuid == mcp.uuid)
            #expect(cli.machine.state == mcp.state)
            #expect(cli.machine.clipboardSharingEnabled == shareClipboard)
            #expect(mcp.clipboardSharingEnabled == shareClipboard)
            #expect(ControlOutput.text(payload).contains(shareClipboard ? "sharing enabled" : "sharing disabled"))
            #expect(cli.machine.state == "not-installed")
            let listed = try #require(service.automation.library.virtualMachines.first { $0.uuid == vm.uuid })
            #expect(cli.machine.path == listed.bundleURL.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let encoded = String(decoding: try encoder.encode(mcp), as: UTF8.self)
            #expect(!encoded.contains(cli.machine.path))
            #expect(!encoded.contains(self.root.lastPathComponent))
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.status])
            #expect(history.map(\.source) == [.mcp(clientName: nil)])
        }
    }

    @Test func macClipboardSharingRequiresGuestCommunication() async throws {
        try await withLibrary { _, service, vm, _ in
            var machine = vm
            machine.configuration.guestAppVersion = "legacy"
            #expect(!service.automation.status(of: machine, interface: .commandLine).clipboardSharingEnabled)
            machine.configuration.guestAppVersion = nil
            machine.configuration.guestAdditionsEnabled = false
            #expect(!service.automation.status(of: machine, interface: .mcp).clipboardSharingEnabled)
        }
    }

    @Test func isolationFlagRejectsLinuxBeforeOpeningASession() async throws {
        try await withLibrary { _, service, vm, _ in
            var linux = vm
            linux.configuration.systemType = .linux
            let context = VMOperationContext(vm: linux, interface: .commandLine) { true }
            await #expect {
                try await service.start(context, isolateClipboard: true, waitFor: .running, timeout: nil, includePNG: false)
            } throws: { error in
                let failure = error as? VMLifecycleFailure
                return (failure?.underlying as? ControlError)?.code == .unsupported
            }
            #expect(service.automation.controller(for: linux) == nil)
        }
    }

    @Test func displayReadsMatchCLIAndUpdatesRequireControlAndALiveVM() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let read = AutomationRequest(vm: vm.uuid, action: .getDisplay)
            let write = AutomationRequest(vm: vm.uuid, action: .setDisplay(.init(automaticallyResizes: false)))
            #expect(read.action.permission == .view)
            #expect(write.action.permission == .control)
            let (reply, _) = try await server.handle(read)
            let cli = try await service.cli.handle(.init(command: .display(vm: vm.name, change: .init()))) { _ in }
            guard case .display(let settings) = reply, case .display(let expected) = cli else {
                Issue.record("Expected display settings" as Comment)
                return
            }
            #expect(settings == expected)
            #expect(try await self.denied(server, write))
            #expect(service.security.recentAutomationRequests(for: identity).map(\.operation) == [.getDisplay])

            try service.security.setAccess(.control, for: identity)
            for invalid in [ControlDisplayChange(), .init(width: 1920), .init(pixelsPerInch: 0), .init(width: 800, height: .max)] {
                await #expect {
                    try await server.handle(.init(vm: vm.uuid, action: .setDisplay(invalid)))
                } throws: { ($0 as? AutomationFailure)?.message == "Invalid display settings." }
            }
            await #expect {
                try await server.handle(write)
            } throws: { ($0 as? AutomationFailure)?.message == "The virtual machine isn’t running." }
            #expect(service.automation.sessionManager.session(for: vm) == nil)
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.setDisplay, .getDisplay])
            #expect(history.map(\.operation.changesMachine) == [true, false])
            service.security.pauseAutomation(for: identity)
            #expect(try await self.denied(server, read))
            #expect(try await self.denied(server, write))
        }
    }

    @Test func windowCommandsShareTheOpenSessionAndPreserveDisplaySettings() async throws {
        try await withLibrary { server, service, first, _ in
            var vm = first
            vm.configuration.systemType = .linux
            let display = VBDisplayDevice(width: 1280, height: 960, automaticallyReconfiguresDisplay: true)
            vm.configuration.hardware.displayDevices = [display]
            try vm.saveConfiguration()
            service.automation.library.reload(animated: false)
            try service.security.setAccess(.control, for: AutomationIdentity(vm))
            let listed = try #require(service.automation.library.virtualMachines.first { $0.uuid == vm.uuid })
            let session = try service.automation.session(for: listed)
            let deadline = ContinuousClock.now + .seconds(5)
            while session.hostWindow?.styleMask.contains(.fullSizeContentView) != false && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let window = try #require(session.hostWindow)
            window.identifier = nil // Don't save a frame for the temporary VM.
            defer { if window.isVisible { window.close() } }

            let request = ControlRequest(command: .window(vm: vm.name, resize: .size(width: 800, height: 500)))
            guard case .window(let custom) = try await service.cli.handle(request, report: { _ in }) else {
                Issue.record("Expected window dimensions" as Comment)
                return
            }
            #expect(custom.width == 800 && custom.height == 500)
            let (reply, _) = try await server.handle(.init(vm: vm.uuid, action: .resizeWindow(.preset(.matchDisplay))))
            guard case .window(let matched) = reply,
                  case .window(let current) = try await service.cli.handle(.init(command: .window(vm: vm.name, resize: nil)), report: { _ in }) else {
                Issue.record("Expected window dimensions" as Comment)
                return
            }
            #expect(current == matched)
            let available = window.contentRect(forFrameRect: try #require(window.screen).visibleFrame)
            let scale = window.backingScaleFactor
            #expect(matched == WindowDimensions(width: min(1280 / scale, available.width),
                                                 height: min(960 / scale, available.height), backingScaleFactor: scale))
            for minimized in [true, true, false] {
                let change = ControlRequest(command: .setWindowMinimized(vm: vm.name, minimized: minimized))
                guard case .window(let result) = try await service.cli.handle(change, report: { _ in }) else {
                    Issue.record("Expected the resulting window state" as Comment)
                    return
                }
                #expect(result.minimized == minimized)
                #expect(window.isMiniaturized == minimized)
                if minimized {
                    await #expect {
                        try await service.cli.handle(request, report: { _ in })
                    } throws: { ($0 as? ControlError)?.code == .invalidState }
                }
            }
            #expect(session.controller.liveConfiguration.hardware.displayDevices == [display])
            try await service.automation.sessionManager.closeStoppedSession(for: listed)
        }
    }

    @Test func windowResizingRequiresMCPControlAndNeverOpensAWindow() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let resize = WindowResize.preset(.matchDisplay)
            let request = AutomationRequest(vm: vm.uuid, action: .resizeWindow(resize))
            #expect(request.action.permission == .control)
            #expect(try await self.denied(server, request))
            #expect(service.security.recentAutomationRequests(for: identity).isEmpty)

            let cli = ControlRequest(command: .window(vm: vm.name, resize: resize))
            #expect(service.permits(cli))
            await #expect {
                try await service.cli.handle(cli) { _ in }
            } throws: { ($0 as? ControlError)?.code == .invalidState }
            try service.security.setAccess(.control, for: identity)
            await #expect {
                try await server.handle(request)
            } throws: { ($0 as? AutomationFailure)?.message.contains("Open the virtual machine window") == true }
            #expect(service.automation.sessionManager.session(for: vm) == nil)
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.resizeWindow])
            #expect(history.first?.operation.changesMachine == true)
            await #expect {
                try await server.handle(.init(vm: vm.uuid, action: .resizeWindow(.size(width: -1, height: 720))))
            } throws: { ($0 as? AutomationFailure)?.message.contains("positive") == true }
        }
    }

    @Test func lifecycleFailuresKeepCLIDetailsPrivateAndAuditOnlyMCP() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            try service.security.setAccess(.control, for: identity)
            let noSession = "The virtual machine isn’t running."
            let requests: [(ControlCommand, AutomationRequest.Action, String)] = [
                (.start(vm: vm.name, options: .init()), .start(waitFor: .interactive, timeout: 60), "Finish installation in VirtualBuddy first."),
                (.pause(vm: vm.name), .pause, noSession),
                (.resume(vm: vm.name), .resume, noSession),
                (.stop(vm: vm.name, force: false, wait: false, confirm: false), .shutdown, noSession)
            ]
            for (command, action, message) in requests {
                await #expect {
                    try await service.cli.handle(.init(command: command)) { _ in }
                } throws: { error in
                    guard let error = error as? ControlError else { return false }
                    return error.code == .invalidState && error.message.contains(vm.name)
                }
                await #expect {
                    try await server.handle(.init(vm: vm.uuid, action: action))
                } throws: { ($0 as? AutomationFailure)?.message == message }
            }
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.shutdown, .resume, .pause, .start])
            #expect(history.allSatisfy { $0.source == .mcp(clientName: nil) })
        }
    }

    @Test func revokedContextCannotStartAnInteractionOrRecordActivity() async throws {
        try await withLibrary { _, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            try service.security.setAccess(.control, for: identity)
            let context = VMOperationContext(vm: vm, interface: .mcp, clientName: "Test") { false }
            await #expect {
                try await service.pause(context)
            } throws: { ($0 as? ControlError)?.code == .accessDisabled }
            await #expect {
                try await service.input(.key("return"), in: context, timeout: nil)
            } throws: { ($0 as? ControlError)?.code == .accessDisabled }
            await #expect {
                try await service.screen(context, condition: nil, timeout: 0, includePNG: true)
            } throws: { ($0 as? ControlError)?.code == .accessDisabled }
            #expect(service.security.recentAutomationRequests(for: identity).isEmpty)
        }
    }

    @Test func debuggingRequiresControlAndFolderAuthorization() async throws {
        try await withLibrary { server, service, vm, _ in
            let project = DebugProject(workspace: self.root.appendingPathComponent("Private.xcodeproj").path, scheme: "App")
            let check = AutomationRequest(vm: vm.uuid, action: .debug(project, create: false))
            let create = AutomationRequest(vm: vm.uuid, action: .debug(project, create: true))
            #expect(try await self.denied(server, check))
            #expect(try await self.denied(server, create))
            try service.security.setAccess(.control, for: AutomationIdentity(vm))
            let (reply, _) = try await server.handle(create)
            guard case .debug(let status) = reply else { Issue.record("Expected a preflight response" as Comment); return }
            #expect(status.configuration == "permissionRequired")
            #expect(!status.created && !status.ready && status.bindingID == nil)
            #expect(!FileManager.default.fileExists(atPath: project.workspace))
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

    @Test func screenMediaAndObservedInputRespectAccessAndPause() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let capture = ScreenCaptureRequest.record(duration: 2, fps: 5)
            let observe = ScreenCaptureRequest.observe(duration: 2, fps: 3, recent: true)
            let feedback = InputObservation(until: .stableAfterChange, frames: 3)
            let input = ControlRequest(command: .input(vm: vm.name, action: .key("return"), observe: feedback))
            let movie = ControlRequest(command: .capture(vm: vm.name, request: capture))
            let history = ControlRequest(command: .capture(vm: vm.name, request: observe))
            #expect(service.permits(movie))
            #expect(service.permits(history))
            #expect(!service.permits(input))
            let action = AutomationRequest.Action.input(.key("return"), geometry: nil, observe: feedback)
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: action)))
            // Authorized even though the stopped guest can't supply frames.
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .capture(capture))))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .capture(observe))))
            #expect(service.security.recentAutomationRequests(for: identity).map(\.operation) == [.observeScreen, .recordScreen])
            try service.security.setAccess(.control, for: identity)
            #expect(service.permits(input))
            service.security.pauseAutomation(for: identity)
            #expect(!service.permits(movie))
            #expect(!service.permits(history))
            #expect(!service.permits(input))
            #expect(try await self.denied(server, .init(vm: vm.uuid, action: .capture(capture))))
            #expect(service.security.recentAutomationRequests(for: identity).count == 2)
            try service.security.resumeAutomation(for: identity)
            #expect(service.permits(movie))
            try service.security.setAccess(.off, for: identity)
            #expect(!service.permits(history))
        }
    }

    private final class TestUserAction: VMUserAction {
        let languages = ["en-US"]
        var allowed = true

        func validate(for vm: VBVirtualMachine) throws {
            guard allowed else { throw Failure("Action disabled") }
        }

        func perform(in dialog: DialogSession, until deadline: ContinuousClock.Instant) async throws {
            try await dialog.send(.key("return"), until: deadline)
            let point = try await dialog.inspect(until: deadline) { text, _ in
                let target = try #require(text.first).bounds
                return CGPoint(x: target.midX, y: target.midY)
            }
            try await dialog.send(.click(point, count: 2), until: deadline)
        }
    }

    @Test func userActionDoesNotGrantAccessToEitherInterface() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let library = service.automation.library
            let security = service.security
            try security.setAccess(.off, for: identity)
            security.lock()
            #expect(!security.isCommandLineAccessEnabled && !security.isMCPAccessEnabled)
            let run = VMRun()
            let authorization = try VMUserActionAuthorization(action: TestUserAction(), vm: vm, identity: identity,
                                                            run: run, security: security, timeout: 5)
            var sent = [DialogSession.Input]()
            var finished = false
            let dialog = DialogSession(read: {
                #expect(service.access(vm) == .off)
                #expect(!service.permits(.init(command: .input(vm: vm.name, action: .key("return")))))
                #expect(!service.permits(.init(command: .screenshot(vm: vm.name))))
                let denied = try await self.denied(server, .init(vm: vm.uuid, action: .input(.key("return"), geometry: nil)))
                #expect(denied)
                return [ScreenText("Private", confidence: 1, bounds: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))]
            }, validate: {
                try authorization.check(in: library, currentRun: run)
            }, input: { input, _ in sent.append(input) })
            let task = try authorization.start(reservations: service.reservations) { (dialog, { finished = true }) }
            try await task.value
            #expect(finished)
            #expect(sent == [.key("return"), .click(CGPoint(x: 0.5, y: 0.5), count: 2)])
            #expect(security.permission(for: identity) == .off && service.access(vm) == .off)
            #expect(!security.isUnlocked && !security.isCommandLineAccessEnabled && !security.isMCPAccessEnabled)
            #expect(throws: ControlError.self) {
                try authorization.start(reservations: service.reservations) { (dialog, {}) }
            }
            await #expect(throws: CancellationError.self) { try await dialog.send(.key("return"), until: .now + .seconds(1)) }
            #expect(sent.count == 2)
        }
    }

    @Test func userActionRechecksPolicyAndBootBeforeSendingMoreInput() async throws {
        try await withLibrary { _, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let library = service.automation.library
            let security = service.security
            enum Change: CaseIterable { case policy, restart, pause, interrupt }
            for change in Change.allCases {
                let action = TestUserAction()
                var run = VMRun()
                let authorization = try VMUserActionAuthorization(action: action, vm: vm, identity: identity,
                                                                run: run, security: security, timeout: 5)
                var sent = [DialogSession.Input]()
                var finished = false
                let dialog = DialogSession(read: {
                    switch change {
                    case .policy: action.allowed = false
                    case .restart: run = VMRun()
                    case .pause:
                        security.pauseAutomation(for: identity)
                        try security.resumeAutomation(for: identity)
                    case .interrupt: authorization.interrupt()
                    }
                    return [ScreenText("Target", confidence: 1, bounds: .zero)]
                }, validate: {
                    try authorization.check(in: library, currentRun: run)
                }, input: { input, _ in sent.append(input) })
                let task = try authorization.start(reservations: service.reservations) { (dialog, { finished = true }) }
                switch change {
                case .policy, .pause:
                    await #expect(throws: Failure.self) { try await task.value }
                case .restart:
                    await #expect(throws: ControlError.self) { try await task.value }
                case .interrupt:
                    await #expect(throws: CancellationError.self) { try await task.value }
                }
                #expect(finished)
                #expect(sent == [.key("return")])
                #expect(service.access(vm) == .view)
            }
        }
    }

    @Test func gestureCleanupPreservesTheOuterInterruptionHandler() async throws {
        try await withLibrary { _, service, vm, _ in
            let session = VirtualMachineSessionUI(with: vm, library: service.automation.library, options: nil)
            let view = VirtualBuddyVMView(frame: .zero)
            session.machineView = view
            var events = [String]()
            let end = session.onAutomationInterruption { events.append("observation") }
            let finishGesture = session.onAutomationInterruption { events.append("gesture") }
            view.interruptAutomation?()
            finishGesture()
            view.interruptAutomation?()
            #expect(events == ["gesture", "observation", "observation"])
            let replacement = VirtualBuddyVMView(frame: .zero)
            session.machineView = replacement
            replacement.interruptAutomation = { events.append("replacement") }
            end()
            #expect(view.interruptAutomation == nil)
            replacement.interruptAutomation?()
            #expect(events.last == "replacement")
        }
    }

    @Test func userActionRejectsAmbiguousAndReplacedBundles() async throws {
        try await withLibrary(duplicate: true) { _, service, vm, _ in
            let library = service.automation.library
            let run = VMRun()
            let authorization = try VMUserActionAuthorization(action: TestUserAction(), vm: vm, identity: AutomationIdentity(vm),
                                                            run: run, security: service.security, timeout: 5)
            #expect(throws: ControlError.self) { try authorization.check(in: library, currentRun: run) }
            try FileManager.default.moveItem(at: vm.bundleURL, to: root.appendingPathComponent("Original"))
            try FileManager.default.moveItem(at: root.appendingPathComponent("Copy.vbvm"), to: vm.bundleURL)
            library.reload(animated: false)
            #expect(!library.hasIdentifierConflict(vm))
            #expect(throws: ControlError.self) { try authorization.check(in: library, currentRun: run) }
        }
    }

    @Test func viewControlAndRevocationApplyToBothInterfaces() async throws {
        try await withLibrary { server, service, vm, _ in
            let key = VMInput.key("return")
            let screenshot = ControlRequest(command: .screenshot(vm: vm.name))
            let input = ControlRequest(command: .input(vm: vm.name, action: key))
            let wait = ControlRequest(command: .waitForScreen(vm: vm.name, condition: .stable, screenshot: false))
            let file = ControlRequest(command: .recordToFile(vm: vm.name, duration: 60, fps: 5))
            let finish = ControlRequest(command: .finishRecording(vm: vm.name))
            #expect(service.permits(file))
            #expect(service.permits(finish))
            let start = ControlRequest(command: .start(vm: vm.name, options: .init(waitFor: .interactive)))
            #expect(service.permits(wait))
            #expect(service.permits(start))
            #expect(service.permits(screenshot))
            #expect(!service.permits(input))
            for action in [AutomationRequest.Action.start(waitFor: .interactive, timeout: 60), .shutdown, .pause, .resume, .input(key, geometry: nil)] {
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
            #expect(!service.permits(wait))
            #expect(!service.permits(file))
            #expect(!service.permits(finish))
            #expect(!service.permits(start))
            #expect(service.permits(.init(command: .start(vm: vm.name, options: .init()))))
            #expect(service.permits(.init(command: .start(vm: vm.name, options: .init(waitForGuest: true)))))
            #expect(service.permits(.init(command: .start(vm: vm.name, options: .init(noClipboard: true)))))
            #expect(!service.permits(.init(command: .start(vm: vm.name, options: .init(noClipboard: true, waitFor: .interactive)))))
            await #expect(throws: ControlError.self) {
                try await service.cli.handle(.init(command: .waitForScreen(vm: vm.name, condition: .stable, screenshot: false), timeout: 3)) { _ in }
            }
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

    @Test func screenWaitUsesViewPermissionAndValidatesLimitsBeforeStarting() async throws {
        try await withLibrary { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let wait = AutomationRequest(vm: vm.uuid, action: .waitForScreen(.stable, timeout: 1))
            #expect(wait.action.permission == .view)
            // A permitted request is audited once even if the machine is stopped.
            #expect(try await self.denied(server, wait))
            #expect(service.security.recentAutomationRequests(for: identity).map(\.operation) == [.waitForScreen])
            service.security.pauseAutomation(for: identity)
            #expect(try await self.denied(server, wait))
            try service.security.resumeAutomation(for: identity)
            try service.security.setAccess(.control, for: identity)
            for invalid in [0, 91, Int.max] {
                #expect(try await self.denied(server, .init(vm: vm.uuid, action: .waitForScreen(.interactive, timeout: invalid))))
                #expect(try await self.denied(server, .init(vm: vm.uuid, action: .start(waitFor: .running, timeout: invalid))))
            }
            #expect(service.security.recentAutomationRequests(for: identity).count == 1)
        }
    }

    @Test func onlyAuthorizedRequestsAppearInTheTargetMachineHistory() async throws {
        try await withLibrary { server, service, vm, hidden in
            let identity = try AutomationIdentity(vm)
            let other = try AutomationIdentity(hidden)
            _ = try await server.handle(.init(action: .list))
            _ = try await server.handle(.init(vm: vm.uuid, action: .status))
            let request = AutomationRequest(vm: vm.uuid, action: .input(.type("sensitive"), geometry: nil))
            #expect(try await self.denied(server, request))
            #expect(service.security.recentAutomationRequests(for: identity).count == 2)
            try service.security.setAccess(.control, for: identity)
            // The VM is stopped. Authorized requests are recorded even when the guest can't act.
            await #expect(throws: AutomationFailure.self) { try await server.handle(request) }
            await #expect(throws: ControlError.self) { try await service.cli.handle(.init(command: .screenshot(vm: vm.name))) { _ in } }
            let history = service.security.recentAutomationRequests(for: identity)
            #expect(history.map(\.operation) == [.screenshot, .type, .status, .list])
            #expect(history.map(\.source) == [.commandLine, .mcp(clientName: nil), .mcp(clientName: nil), .mcp(clientName: nil)])
            #expect(service.security.recentAutomationRequests(for: other).isEmpty)
        }
    }

    @Test func vmSettingsAuthenticateOneChangeWithoutUnlockingSecurity() async throws {
        try await withLibrary { server, service, vm, other in
            let identity = try AutomationIdentity(vm)
            let library = service.automation.library
            let session = service.security
            try session.setCommandLineAccessEnabled(true)
            session.lock()
            await #expect(throws: Failure.self) {
                try await session.changeAutomationAccess(.control, for: identity, replacing: .view, in: library, authenticateIfLocked: false, review: .confirmed)
            }
            #expect(!service.permits(.init(command: .input(vm: vm.name, action: .key("return")))))
            try await session.changeAutomationAccess(.control, for: identity, replacing: .view, in: library, authenticateIfLocked: true, review: .confirmed)
            #expect(!session.isUnlocked)
            #expect(session.isCommandLineAccessEnabled)
            #expect(!session.isMCPAccessEnabled)
            #expect(session.permission(for: other) == .off)
            #expect(throws: Failure.self) { try session.setMCPAccessEnabled(true) }
            #expect(service.permits(.init(command: .input(vm: vm.name, action: .key("return")))))
            let (reply, _) = try await server.handle(.init(vm: vm.uuid, action: .status))
            guard case .status(let machine) = reply else { Issue.record("Expected status" as Comment); return }
            #expect(machine.access == "control")

            session.pauseAutomation(for: identity)
            try await session.changeAutomationAccess(.view, for: identity, replacing: .control, in: library, authenticateIfLocked: true)
            #expect(session.permission(for: vm) == .view)
            #expect(session.isAutomationPaused(for: identity))
            #expect(service.access(vm) == .off)
            try await session.changeAutomationAccess(.off, for: identity, replacing: .view, in: library, authenticateIfLocked: true)
            #expect(session.permission(for: vm) == .off)
            #expect(!session.isUnlocked)
            try await session.unlock()
            try session.setAllowsAnyMCPAgent(false)
            #expect(!session.hasGrants)
        }
    }

    @Test func globallyDisabledInterfacesBlockIncreasesButAllowRevocation() async throws {
        try await withLibrary(allowAnyAgent: false) { _, service, vm, other in
            let session = service.security
            let library = service.automation.library
            let original = try AutomationIdentity(vm)
            let second = try AutomationIdentity(other)
            await #expect(throws: Failure.self) {
                try await session.changeAutomationAccess(.control, for: original, replacing: .view, in: library,
                                                          authenticateIfLocked: false, review: .dontShowAgain)
            }
            await #expect(throws: Failure.self) {
                try await session.changeAutomationAccess(.view, for: second, replacing: .off, in: library,
                                                          authenticateIfLocked: false, review: .confirmed)
            }
            #expect(!session.skipsAutomationConfirmation)
            #expect(session.permission(for: vm) == .view)
            #expect(session.permission(for: other) == .off)
            try await session.changeAutomationAccess(.off, for: original, replacing: .view, in: library, authenticateIfLocked: false)
            #expect(!session.hasGrants)
        }
    }

    @Test func disablingTheLastInterfaceDuringAuthenticationCancelsTheIncrease() async throws {
        try await withLibrary { _, service, vm, _ in
            let storage = SecuritySettingsStorage.inMemory()
            let settings = SecuritySettingsSession(storage: storage) { _ in }
            try await settings.unlock()
            try settings.setCommandLineAccessEnabled(true)
            let editor = SecuritySettingsSession(storage: storage) { _ in
                try settings.setCommandLineAccessEnabled(false)
            }
            let identity = try AutomationIdentity(vm)
            await #expect(throws: Failure.self) {
                try await editor.changeAutomationAccess(.view, for: identity, replacing: .off, in: service.automation.library,
                                                        authenticateIfLocked: true, review: .dontShowAgain)
            }
            let saved = try storage.automationGrants()
            #expect(saved.machines.isEmpty)
            #expect(saved.skipConfirmation != true)
        }
    }

    @Test func skippingConfirmationPersistsAcrossVMsWithoutGrantingOrUnlockingAnythingElse() async throws {
        try await withLibrary { _, service, vm, other in
            let library = service.automation.library
            let storage = SecuritySettingsStorage.inMemory()
            let session = SecuritySettingsSession(storage: storage) { _ in }
            let first = try AutomationIdentity(vm)
            let second = try AutomationIdentity(other)
            try await session.unlock()
            if #available(macOS 15, *) {
                try session.setMCPAccessEnabled(true)
            } else {
                try session.setCommandLineAccessEnabled(true)
            }
            await #expect(throws: Failure.self) {
                try await session.changeAutomationAccess(.view, for: first, replacing: .off, in: library, authenticateIfLocked: false)
            }
            try await session.changeAutomationAccess(.view, for: first, replacing: .off, in: library,
                                                      authenticateIfLocked: false, review: .dontShowAgain)
            #expect(session.skipsAutomationConfirmation)
            #expect(session.permission(for: other) == .off)

            var authentications = 0
            let relaunched = SecuritySettingsSession(storage: storage) { _ in authentications += 1 }
            #expect(relaunched.skipsAutomationConfirmation)
            #expect(throws: Failure.self) { try relaunched.restoreAutomationConfirmations() }
            await #expect(throws: Failure.self) {
                try await relaunched.changeAutomationAccess(.control, for: second, replacing: .off, in: library, authenticateIfLocked: false)
            }
            try await relaunched.changeAutomationAccess(.control, for: second, replacing: .off, in: library, authenticateIfLocked: true)
            #expect(authentications == 1)
            #expect(!relaunched.isUnlocked)
            #expect(relaunched.permission(for: other) == .control)
            try await relaunched.unlock()
            try relaunched.restoreAutomationConfirmations()
            #expect(!relaunched.skipsAutomationConfirmation)
            #expect(relaunched.permission(for: vm) == .view)
            #expect(relaunched.permission(for: other) == .control)
            await #expect(throws: Failure.self) {
                try await relaunched.changeAutomationAccess(.control, for: first, replacing: .view, in: library, authenticateIfLocked: false)
            }
        }
    }

    @Test func cancelledOrOutdatedPermissionChangesCannotGrantAccess() async throws {
        try await withLibrary { _, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            let library = service.automation.library
            let storage = SecuritySettingsStorage.inMemory()
            let cancelled = SecuritySettingsSession(storage: storage) { _ in throw CancellationError() }
            await #expect(throws: CancellationError.self) {
                try await cancelled.changeAutomationAccess(.view, for: identity, replacing: .off, in: library, authenticateIfLocked: true, review: .dontShowAgain)
            }
            #expect(!cancelled.hasGrants)
            #expect(!cancelled.skipsAutomationConfirmation)

            let settings = SecuritySettingsSession(storage: storage) { _ in }
            try await settings.unlock()
            try settings.setCommandLineAccessEnabled(true)
            try settings.setAccess(.view, for: identity)
            let stale = SecuritySettingsSession(storage: storage) { _ in
                // A user revokes the grant while the VM window is asking for authentication.
                try settings.setAccess(.off, for: identity)
            }
            await #expect(throws: Failure.self) {
                try await stale.changeAutomationAccess(.control, for: identity, replacing: .view, in: library, authenticateIfLocked: true, review: .dontShowAgain)
            }
            #expect(stale.permission(for: vm) == .off)
            #expect(!stale.skipsAutomationConfirmation)
            #expect(settings.effectiveAccess(for: identity) == .off)
        }
    }

    @Test func duplicateIdentifierBlocksEvenTheApprovedOriginal() async throws {
        try await withLibrary(duplicate: true) { server, service, vm, _ in
            let identity = try AutomationIdentity(vm)
            try service.security.setCommandLineAccessEnabled(true)
            await #expect(throws: Failure.self) {
                try await service.security.changeAutomationAccess(.control, for: identity, replacing: .view,
                                                                  in: service.automation.library, authenticateIfLocked: true, review: .confirmed)
            }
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
