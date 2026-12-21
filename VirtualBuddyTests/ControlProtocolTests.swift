import ArgumentParser
import Foundation
import Testing
import VirtualWormhole
@testable import VirtualBuddy

struct ControlProtocolTests {
    @Test(arguments: [
        ("host:8080", TunnelSide(onHost: true, endpoint: .tcp(8080)), "host:8080"),
        ("guest:80", TunnelSide(onHost: false, endpoint: .tcp(80)), "guest:80"),
        ("HOST:tcp:443", TunnelSide(onHost: true, endpoint: .tcp(443)), "host:443"),
        ("guest:tcp6:8080", TunnelSide(onHost: false, endpoint: .tcp6(8080)), "guest:tcp6:8080"),
        ("host:/tmp/service.sock", TunnelSide(onHost: true, endpoint: .unix("/tmp/service.sock")), "host:/tmp/service.sock"),
    ])
    func tunnelEndsAreWrittenAsASideAndAnAddress(text: String, side: TunnelSide, description: String) {
        #expect(TunnelSide(text) == side)
        #expect(side.description == description)
        #expect(TunnelSide(description) == side)
    }

    @Test(arguments: ["8080", "host", "host:", "host:0", "host:65536", "mac:8080", "guest:udp:53", "host:relative/path", "host:/tmp/../etc/passwd", "host:/tmp/"])
    func invalidTunnelEndsAreRejected(text: String) {
        #expect(TunnelSide(text) == nil)
    }

    @Test func aTunnelConnectsTheTwoSides() throws {
        let host = TunnelSide(onHost: true, endpoint: .tcp(8080))
        let guest = TunnelSide(onHost: false, endpoint: .tcp(80))

        let toGuest = try #require(ServiceTunnel(listen: host, destination: guest))
        #expect(toGuest.listensOnHost)
        #expect(toGuest.listenSide == host)
        #expect(toGuest.destinationSide == guest)

        let toHost = try #require(ServiceTunnel(listen: guest, destination: host))
        #expect(!toHost.listensOnHost)
        #expect(toHost.destinationSide == host)

        #expect(ServiceTunnel(listen: host, destination: host) == nil)
        #expect(ServiceTunnel(listen: guest, destination: guest) == nil)
    }

    @Test func tunnelsAreFoundByWhereTheyListenOrByTheStartOfTheirIdentifier() throws {
        let web = ServiceTunnel(listensOnHost: true, listener: .tcp(8080), destination: .tcp(80))
        let database = ServiceTunnel(listensOnHost: false, listener: .tcp(8080), destination: .tcp(5432))
        let tunnels = [web, database]

        #expect(try ServiceTunnel.resolve("host:8080", in: tunnels) == web)
        #expect(try ServiceTunnel.resolve("guest:8080", in: tunnels) == database)
        #expect(try ServiceTunnel.resolve(String(web.id.uuidString.lowercased().prefix(13)), in: tunnels) == web)
        #expect(try ServiceTunnel.resolve(database.id.uuidString, in: tunnels) == database)

        #expect(throws: ControlError(.notFound, "There's no service tunnel matching \"host:9\".")) { try ServiceTunnel.resolve("host:9", in: tunnels) }
        #expect(code(of: { try ServiceTunnel.resolve("ab", in: tunnels) }) == .notFound)
        #expect(code(of: { try ServiceTunnel.resolve("00000000", in: tunnels) }) == .notFound)

        let twin = ServiceTunnel(listensOnHost: true, listener: .tcp(8080), destination: .tcp(81))
        #expect(code(of: { try ServiceTunnel.resolve("host:8080", in: [web, twin]) }) == .ambiguous)
    }

    private struct Machine: Equatable {
        var name: String
        var uuid = UUID()
        var path: String
    }

    private func resolve(_ reference: String, in machines: [Machine]) throws -> Machine {
        try VMReference.resolve(reference, in: machines, name: \.name, uuid: \.uuid, path: \.path)
    }

    private func code<T>(of body: () throws -> T) -> ControlError.Code? {
        do {
            _ = try body()
            return nil
        } catch {
            return (error as? ControlError)?.code
        }
    }

    @Test func virtualMachinesAreFoundByNameIdentifierOrPath() throws {
        let sequoia = Machine(name: "Sequoia", path: "/Library/VMs/Sequoia.vbvm")
        let copy = Machine(name: "Sequoia Copy", uuid: sequoia.uuid, path: "/Library/VMs/Sequoia Copy.vbvm")
        let ubuntu = Machine(name: "Ubuntu", path: "/Library/VMs/Ubuntu.vbvm")
        let machines = [sequoia, copy, ubuntu]

        #expect(try resolve("sequoia", in: machines) == sequoia)
        #expect(try resolve("Sequoia Copy", in: machines) == copy)
        #expect(try resolve(ubuntu.uuid.uuidString.lowercased(), in: machines) == ubuntu)
        #expect(try resolve("/Library/VMs/../VMs/Ubuntu.vbvm", in: machines) == ubuntu)

        #expect(code(of: { try resolve("Tahoe", in: machines) }) == .notFound)
        #expect(code(of: { try resolve("/Library/VMs/Tahoe.vbvm", in: machines) }) == .notFound)

        // A copy made outside of the app has the identifier of its original, so only the path tells them apart.
        do {
            _ = try resolve(sequoia.uuid.uuidString, in: machines)
            Issue.record("An identifier shared by two virtual machines doesn't refer to either" as Comment)
        } catch let error as ControlError {
            #expect(error.code == .ambiguous)
            #expect(error.message.contains(sequoia.path) && error.message.contains(copy.path))
        }

        // A name that happens to read as an identifier is still a name.
        let named = Machine(name: ubuntu.uuid.uuidString, path: "/Library/VMs/Named.vbvm")
        #expect(try resolve(ubuntu.uuid.uuidString, in: machines + [named]) == named)
    }

    @Test func baseImagesAreFoundTheSameWayAsVirtualMachines() throws {
        let clean = Machine(name: "Sequoia Clean", path: "/Library/VMs/Sequoia Clean.vbbase")
        let xcode = Machine(name: "Sequoia Xcode", path: "/Library/VMs/Sequoia Xcode.vbbase")
        let images = [clean, xcode]

        func resolve(_ reference: String, in images: [Machine]) throws -> Machine {
            try BaseImageReference.resolve(reference, in: images, name: \.name, uuid: \.uuid, path: \.path)
        }

        #expect(try resolve("sequoia clean", in: images) == clean)
        #expect(try resolve(xcode.uuid.uuidString, in: images) == xcode)
        #expect(try resolve("/Library/VMs/Sequoia Xcode.vbbase", in: images) == xcode)

        // The message is what tells the user which list to look at.
        do {
            _ = try resolve("Tahoe", in: images)
            Issue.record("A name that no base image has doesn't refer to one" as Comment)
        } catch let error as ControlError {
            #expect(error.code == .notFound)
            #expect(error.message.contains("base image") && error.message.contains("vbctl base list"))
        }

        let copy = Machine(name: "Copy", uuid: clean.uuid, path: "/Library/VMs/Copy.vbbase")
        #expect(code(of: { try resolve(clean.uuid.uuidString, in: images + [copy]) }) == .ambiguous)
    }

    @Test func pathsAreSentToTheAppInFull() {
        #expect(VMReference.normalized("Sequoia", relativeTo: "/Users/me") == "Sequoia")
        #expect(VMReference.normalized("./Sequoia.vbvm", relativeTo: "/Users/me/VMs") == "/Users/me/VMs/Sequoia.vbvm")
        #expect(VMReference.normalized("../Other/Sequoia.vbvm", relativeTo: "/Users/me/VMs") == "/Users/me/Other/Sequoia.vbvm")
        #expect(VMReference.normalized("/Volumes/VMs/Sequoia.vbvm", relativeTo: "/Users/me") == "/Volumes/VMs/Sequoia.vbvm")
        #expect(VMReference.normalized("~/VMs/Sequoia.vbvm", relativeTo: "/") == NSHomeDirectory() + "/VMs/Sequoia.vbvm")
    }

    @Test func everyFailureHasAnExitCodeThatScriptsCanTellApart() {
        let codes = Dictionary(grouping: ControlError.Code.allCases) { ControlError($0, "").exitCode }
        #expect(codes[1] == [.failure])
        #expect(codes[3] == [.accessDisabled, .unreachable, .incompatibleVersion])
        #expect(codes[4] == [.notFound, .ambiguous])
        #expect(codes[5] == [.invalidState])
        #expect(codes[6] == [.guestUnavailable, .unsupported])
        #expect(codes[7] == [.timedOut])
        #expect(codes[8] == [.reviewRequired, .restrictedByOrganization])
        #expect(codes[9] == [.busy])
        #expect(codes[10] == [.reservationLost])
        // 0 is success, 2 is taken by shells and 64 by the argument parser.
        #expect(Set(codes.keys).isDisjoint(with: [0, 2, 64]))
    }

    @Test func captureOptionsAreValidatedBeforeSendingInput() throws {
        let observe = try VBCtl.ObserveScreen.parse(["Sequoia"])
        let record = try VBCtl.RecordScreen.parse(["Sequoia", "--json"])
        #expect(observe.duration == 2 && observe.fps == 3 && !observe.recent)
        #expect(record.duration == 3 && record.fps == 10)
        #expect(InputObservation(until: .changed).timeout == 5)
        #expect(InputObservation(until: .changed, timeout: 0.25, frames: 8).isValid)
        #expect(!InputObservation(until: .stable, frames: 9).isValid)
        let key = try VBCtl.Input.Key.parse(["Sequoia", "command+space", "--observe", "stable_after_change", "--frames", "4", "--json"])
        #expect(key.options.observe == .stableAfterChange && key.options.frames == 4)
        #expect(throws: Error.self) { try VBCtl.Input.Key.parse(["Sequoia", "return", "--frames", "2"]) }
        #expect(throws: Error.self) { try VBCtl.Input.Key.parse(["Sequoia", "return", "--observe", "changed", "--timeout", "91"]) }
        #expect(throws: Error.self) { try VBCtl.Input.Key.parse(["Sequoia", "return", "--observe", "changed", "--frames", "10", "--json"]) }
        #expect(throws: Error.self) { try VBCtl.ObserveScreen.parse(["Sequoia", "--duration", "5", "--fps", "3"]) }
        #expect(throws: Error.self) { try VBCtl.RecordScreen.parse(["Sequoia", "--duration", "11", "--json"]) }
        #expect(!ScreenCaptureRequest.observe(duration: .max, fps: .max, recent: false).isValid)
        #expect(!InputObservation(until: .changed, timeout: .nan).isValid)
    }

    @Test func mediaBytesAreBoundedAndKeptOutsideTheEnvelope() throws {
        let frame = Data(repeating: 1, count: 512)
        let movie = Data(repeating: 2, count: 2 << 20)
        let next = Data(repeating: 3, count: 31)
        var media = ScreenMedia(width: 640, height: 480, frames: [.init(timestamp: 0, jpeg: frame),
                                                                  .init(timestamp: 1, jpeg: next, changed: true)],
                                duration: 2, fps: 10, videoByteCount: movie.count, mp4: movie)
        let bytes = try media.detachBytes()
        #expect(bytes == frame + next + movie)
        #expect(try JSONEncoder().encode(media).count < 1024)
        #expect(throws: AutomationFailure.self) { try media.attachBytes(bytes.dropLast()) }
        try media.attachBytes(bytes)
        #expect(media.frames.first?.jpeg == frame)
        #expect(media.frames.last?.jpeg == next)
        #expect(media.frames.last?.changed == true)
        #expect(media.mp4 == movie)
        media.videoByteCount = Int.max
        #expect(throws: AutomationFailure.self) { try media.validatedByteCount() }
        media.videoByteCount = ScreenMedia.byteLimit
        #expect(throws: AutomationFailure.self) { try media.validatedByteCount() }
    }

    @Test func fileRecordingUsesItsOwnLimitsAndKeepsPathsLocal() throws {
        let path = "/private/tmp/evidence.mp4"
        let record = try VBCtl.RecordScreen.parse(["booted", "--output", path, "--duration", "1800", "--fps", "5", "--json"])
        let request = ControlRequest(command: record.command)
        let data = try JSONEncoder().encode(request)
        #expect(!String(decoding: data, as: UTF8.self).contains("evidence.mp4"))
        guard case .recordToFile("booted", 1800, 5, true) = try JSONDecoder().decode(ControlRequest.self, from: data).command else {
            Issue.record("Missing recording options" as Comment)
            return
        }
        #expect(request.command.target == "booted")
        let stop = try VBCtl.RecordScreen.parse(["booted", "--stop"])
        #expect(stop.command.target == "booted")
        for flags in [["--duration", "0"], ["--duration", "1801"], ["--fps", "0"], ["--fps", "61"], ["--stop"], ["--timeout", "22"]] {
            #expect(throws: Error.self) { try VBCtl.RecordScreen.parse(["Test", "-o", path] + flags) }
        }
        #expect(throws: Error.self) { try VBCtl.RecordScreen.parse(["Test", "--stop", "--duration", "3"]) }
        #expect(throws: Error.self) { try VBCtl.RecordScreen.parse(["Test", "--stop", "--hide-cursor"]) }
        #expect(!ScreenCaptureRequest.record(duration: 11, fps: 1).isValid)
    }

    @Test func higherFrameRatesAreExclusiveToFileRecordings() throws {
        let file = try VBCtl.RecordScreen.parse(["Test", "-o", "run.mp4"])
        #expect(file.fps == 30)
        let fast = try VBCtl.RecordScreen.parse(["Test", "-o", "run.mp4", "--fps", "60"])
        guard case .recordToFile("Test", 3, 60, true) = fast.command else {
            Issue.record("Expected a 60 fps file recording" as Comment)
            return
        }
        #expect(try VBCtl.RecordScreen.parse(["Test", "--json"]).fps == 10)
        #expect(throws: Error.self) { try VBCtl.RecordScreen.parse(["Test", "--json", "--fps", "11"]) }
        #expect(!ScreenCaptureRequest.record(duration: 1, fps: 30).isValid)
        #expect(!ScreenCaptureRequest.observe(duration: 1, fps: 11, recent: false).isValid)
    }

    @Test(arguments: [false, true])
    func guestCursorVisibilitySurvivesTheControlSocket(hide: Bool) throws {
        let args = ["Test", "--json"] + (hide ? ["--hide-cursor"] : [])
        for file in [false, true] {
            let record = try VBCtl.RecordScreen.parse(args + (file ? ["-o", "run.mp4"] : []))
            let data = try JSONEncoder().encode(ControlRequest(command: record.command))
            let command = try JSONDecoder().decode(ControlRequest.self, from: data).command
            switch command {
            case .recordToFile("Test", _, _, let show) where file,
                 .capture("Test", .record, let show) where !file:
                #expect(show == !hide)
            default:
                Issue.record("Expected a recording request" as Comment)
            }
        }
    }

    @Test func minimizedStartupAndWindowActionsAreExplicit() throws {
        let start = try VBCtl.Start.parse(["Test", "--minimized", "--wait-for", "interactive"])
        guard case .start("Test", let options) = start.command else {
            Issue.record("Expected start options" as Comment)
            return
        }
        #expect(options.minimized && options.waitsForScreen)
        #expect(try !VBCtl.Start.parse(["Test"]).minimized)
        #expect(try VBCtl.Window.parse(["Test", "--restore"]).restore)
        #expect(try VBCtl.Window.parse(["Test", "--minimize"]).minimize)
        #expect(ControlCommand.setWindowMinimized(vm: "Test", minimized: true).target == "Test")
        for flags in [["--minimize", "--restore"], ["--minimize", "--size", "800x600"], ["--restore", "--fit-screen"]] {
            #expect(throws: Error.self) { try VBCtl.Window.parse(["Test"] + flags) }
        }
    }

    @Test func shutdownConfirmationIsOptInAndImpliesWaiting() throws {
        for flag in ["--yes", "-y"] {
            let stop = try VBCtl.Stop.parse(["Sequoia", flag, "--timeout", "12"])
            let request = ControlRequest(command: stop.command, timeout: stop.options.timeout)
            let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))
            guard case .stop("Sequoia", false, true, true) = decoded.command else {
                Issue.record("The shutdown request lost its confirmation or wait flag." as Comment)
                return
            }
            #expect(decoded.timeout == 12)
            #expect(throws: Error.self) { try VBCtl.Stop.parse(["Sequoia", flag, "--force"]) }
        }
        let plain = try VBCtl.Stop.parse(["Sequoia"])
        #expect(!plain.yes && !plain.wait && !plain.force)
        let waiting = try VBCtl.Stop.parse(["Sequoia", "--wait"])
        #expect(!waiting.yes && waiting.wait)
        #expect(throws: Error.self) { try VBCtl.Stop.parse(["Sequoia", "--yes", "--timeout", "0"]) }
    }

    @Test func clipboardIsolationIsOptInAndIndependentOfStartupWaits() throws {
        let plain = try VBCtl.Start.parse(["Sequoia"])
        #expect(!plain.noClipboard)
        for wait in [["--wait-for-guest"], ["--wait-for", "interactive"]] {
            let start = try VBCtl.Start.parse(["Sequoia", "--no-clipboard"] + wait)
            let request = ControlRequest(command: start.command)
            let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))
            guard case .start("Sequoia", let options) = decoded.command else {
                Issue.record("Expected a start request." as Comment)
                return
            }
            #expect(options.noClipboard)
            #expect(options.waitForGuest == start.waitForGuest)
            #expect(options.waitFor == start.waitFor)
            #expect(!options.discardSavedState)
        }
    }

    @Test func startupScreenWaitIsOptIn() throws {
        let start = try VBCtl.Start.parse(["Sequoia"])
        #expect(start.waitFor == .running)
        let guest = try VBCtl.Start.parse(["Sequoia", "--wait-for-guest"])
        #expect(guest.waitForGuest && guest.waitFor == .running)
        let interactive = try VBCtl.Start.parse(["Sequoia", "--wait-for", "interactive", "--screenshot", "--json"])
        #expect(interactive.waitFor == .interactive && interactive.screen.screenshot)
        #expect(throws: Error.self) { try VBCtl.Start.parse(["Sequoia", "--wait-for", "display", "--dfu"]) }
        #expect(throws: Error.self) { try VBCtl.Start.parse(["Sequoia", "--wait-for", "interactive", "--wait-for-guest"]) }
        #expect(throws: Error.self) { try VBCtl.Start.parse(["Sequoia", "--screenshot", "--json"]) }
    }

    @Test func windowSizesAreExclusiveAndUseHostPoints() throws {
        let query = try VBCtl.Window.parse(["booted"])
        #expect(query.resize == nil)
        let custom = try VBCtl.Window.parse(["Sequoia", "--size", "1280x720"])
        #expect(custom.resize == .size(width: 1280, height: 720))
        for preset in WindowResize.Preset.allCases {
            let window = try VBCtl.Window.parse(["booted", "--" + preset.rawValue])
            let request = ControlRequest(command: .window(vm: window.machine.reference, resize: window.resize))
            let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))
            #expect(decoded.command.target == "booted")
            guard case .window(_, let resize) = decoded.command else { Issue.record("Expected window command" as Comment); return }
            #expect(resize == .preset(preset))
        }
        for args in [["--size", "0x480"], ["--size", "1280"], ["--size", "640x480", "--match-display"],
                     ["--fit-screen", "--point-accurate"]] {
            #expect(throws: Error.self) { try VBCtl.Window.parse(["booted"] + args) }
        }

        let dimensions = WindowDimensions(width: 960, height: 540, backingScaleFactor: 2)
        let output = try ControlOutput.json(.window(dimensions))
        #expect(try JSONDecoder().decode(WindowDimensions.self, from: Data(output.utf8)) == dimensions)
        #expect(ControlOutput.text(.window(dimensions)).contains("960 × 540 points"))
    }

    @Test func screenWaitArgumentsReachTheApp() throws {
        let token = UUID()
        func condition(_ arguments: [String]) throws -> AutomationRequest.ScreenCondition? {
            let wait = try VBCtl.WaitForScreen.parse(["Sequoia"] + arguments)
            let request = ControlRequest(command: wait.command, timeout: wait.options.timeout)
            let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))
            guard case .waitForScreen("Sequoia", let condition, false) = decoded.command else { return nil }
            #expect(decoded.timeout == wait.options.timeout)
            return condition
        }
        #expect(try condition([]) == .interactive)
        #expect(try condition(["--condition", "stable"]) == .stable)
        #expect(try condition(["--condition", "changed"]) == .changed(since: nil))
        #expect(try condition(["--since", token.uuidString, "--timeout", "0.25"]) == .changed(since: token))
        #expect(throws: Error.self) { try condition(["--condition", "stable", "--since", token.uuidString]) }
        #expect(throws: Error.self) { try condition(["--since", "invalid"]) }
        #expect(throws: Error.self) { try condition(["--timeout", "91"]) }
        #expect(throws: Error.self) { try condition(["--timeout", "nan"]) }
    }

    @Test func screenOutputKeepsTheFingerprintWithoutRequiringAPNG() throws {
        let token = UUID()
        var screen = ControlScreen(width: 1280, height: 720, fingerprint: token, timedOut: false,
                                   guestAppConnected: false, readiness: .interactive, readinessSource: .visual)
        #expect(ControlOutput.text(.screen(screen)) == token.uuidString)
        func jsonResult() throws -> ControlScreen {
            let json = try ControlOutput.json(.screen(screen))
            return try JSONDecoder().decode(ControlScreen.self, from: Data(json.utf8))
        }
        let metadata = try jsonResult()
        #expect(metadata.fingerprint == token && metadata.png == nil)
        #expect(metadata.readinessSource == .visual)
        screen.timedOut = true
        screen.png = Data([0x89, 0x50, 0x4E, 0x47])
        let timeout = try jsonResult()
        #expect(timeout.timedOut && timeout.png == screen.png)
    }

    @Test func requestsAndRepliesSurviveTheTripOverTheSocket() throws {
        let listen = TunnelSide(onHost: true, endpoint: .unix("/tmp/service.sock"))
        let destination = TunnelSide(onHost: false, endpoint: .tcp6(8080))
        let request = ControlRequest(command: .tunnelAdd(vm: "Sequoia", listen: listen, destination: destination, wait: true), timeout: 30)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))

        #expect(decoded.version == ControlProtocol.version)
        #expect(decoded.timeout == 30)
        guard case .tunnelAdd("Sequoia", listen, destination, true) = decoded.command else {
            Issue.record("The command changed on the way" as Comment)
            return
        }

        let failure = ControlReply.failure(ControlError(.reviewRequired, "Needs review."))
        guard case .failure(let error) = try JSONDecoder().decode(ControlReply.self, from: JSONEncoder().encode(failure)) else {
            Issue.record("The reply changed on the way" as Comment)
            return
        }
        #expect(error == ControlError(.reviewRequired, "Needs review."))
    }

    @Test func baseImageCommandsSurviveTheTripOverTheSocket() throws {
        func roundTrip(_ command: ControlCommand) throws -> ControlCommand {
            try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(ControlRequest(command: command))).command
        }

        guard case .baseList = try roundTrip(.baseList),
              case .baseCreate("Sequoia", nil) = try roundTrip(.baseCreate(vm: "Sequoia", name: nil)),
              case .baseCreate("Sequoia", "Clean") = try roundTrip(.baseCreate(vm: "Sequoia", name: "Clean")),
              case .create("Runner", "Clean", true) = try roundTrip(.create(name: "Runner", base: "Clean", start: true)),
              case .reset("Runner") = try roundTrip(.reset(vm: "Runner"))
        else {
            Issue.record("A command changed on the way" as Comment)
            return
        }
    }

    @Test func baseImagesAreListedWithWhatTheyTakeUpAndWhoUsesThem() throws {
        let baseImage = ControlBaseImage(
            name: "Sequoia Clean",
            uuid: UUID(),
            path: "/Library/VMs/Sequoia Clean.vbbase",
            system: "mac",
            osVersion: "15.5",
            created: Date(timeIntervalSince1970: 0),
            source: "Sequoia",
            diskBytes: 64 << 30,
            allocatedBytes: 21 << 30,
            virtualMachines: ["Runner 1", "Runner 2"]
        )

        #expect(ControlOutput.text(.baseImages([])) == "No base images.")

        // Sizes are in the units the app shows disks in, where this is the 64 GB that a boot disk has by default.
        let disk = ByteCountFormatter.string(fromByteCount: 64 << 30, countStyle: .binary)
        let allocated = ByteCountFormatter.string(fromByteCount: 21 << 30, countStyle: .binary)
        #expect(disk.hasPrefix("64"))

        #expect(ControlOutput.text(.baseImages([baseImage])) == ControlOutput.table(
            ["NAME", "SYSTEM", "DISK", "ON THIS MAC", "VIRTUAL MACHINES"],
            [["Sequoia Clean", "macOS 15.5", disk, allocated, "2"]]
        ))

        let detail = ControlOutput.text(.baseImage(baseImage))
        #expect(detail.contains("Virtual machines: Runner 1, Runner 2"))
        #expect(detail.contains("\(disk), \(allocated) on this Mac"))
        #expect(detail.contains("from Sequoia"))

        let json = try ControlOutput.json(.baseImage(baseImage))
        #expect(json.contains("\"diskBytes\" : \(64 << 30)"))
        #expect(json.contains("\"virtualMachines\" : ["))

        // A virtual machine that wasn't created from a base image reads the same as before there were any.
        let machine = ControlMachine(name: "Sequoia", uuid: UUID(), path: "/Library/VMs/Sequoia.vbvm",
                                     system: "mac", state: "stopped", clipboardSharingEnabled: false)
        let detailOf: (ControlMachine) -> String = {
            ControlOutput.text(.machine(ControlMachineDetail(machine: $0, tunnelCount: 0, pendingTunnelCount: 0)))
        }
        #expect(!detailOf(machine).contains("Base image"))
        #expect(!(try ControlOutput.json(.machines([machine]))).contains("baseImage"))

        var linked = machine
        linked.baseImage = "Sequoia Clean"
        #expect(detailOf(linked).contains("Base image: Sequoia Clean"))
    }

    @Test func reservationsValidateSelectionAndUseExplicitOwnerFirst() throws {
        for invalid in [[], ["--base", "Test", "vm"], ["vm", "--create"], ["vm", "--ttl", "0"]] {
            #expect(throws: (any Error).self) { try VBCtl.Reserve.parse(invalid) }
        }
        let borrow = try VBCtl.Reserve.parse(["A", "B", "--json"])
        #expect(borrow.candidates == ["A", "B"])
        #expect(borrow.ttl == 3600)
        let fresh = try VBCtl.Reserve.parse(["--base", "Clean", "--create", "--ttl", "12"])
        #expect(fresh.base == "Clean" && fresh.create && fresh.ttl == 12)
        let id = UUID()
        let env = ["VBCTL_RESERVATION": id.uuidString]
        #expect(try fresh.options.reservationID(environment: env) == id)
        let explicit = UUID()
        let renew = try VBCtl.Renew.parse(["--reservation", explicit.uuidString])
        #expect(try renew.options.reservationID(environment: env) == explicit)
        #expect(throws: ControlError.self) { try fresh.options.reservationID(environment: ["VBCTL_RESERVATION": "bad"]) }
        #expect(throws: (any Error).self) { try VBCtl.Release.parse(["--trash", "A"]) }
        #expect(throws: (any Error).self) { try VBCtl.Release.parse(["--keep", "--trash", id.uuidString]) }
        let request = ControlRequest(command: .release(keep: false, trash: explicit), reservationID: id)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.reservationID == id)
        guard case .release(false, explicit) = decoded.command else { Issue.record("Expected release" as Comment); return }
    }

    @Test func outputKeepsColumnsAlignedWithoutTrailingSpaces() {
        let table = ControlOutput.table(["NAME", "STATE"], [["Sequoia", "running"], ["Ubuntu 24.04", "stopped"]])
        #expect(table == """
        NAME          STATE
        Sequoia       running
        Ubuntu 24.04  stopped
        """)

        let json = ControlOutput.json(ControlError(.notFound, "Nothing there."))
        #expect(json.contains("\"code\" : \"notFound\""))
        #expect(json.contains("\"message\" : \"Nothing there.\""))
    }
}
