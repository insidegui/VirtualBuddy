import ArgumentParser
import Foundation

/// Controls VirtualBuddy and its virtual machines from the command line.
///
/// The tool is the app's own executable under another name. It requests VM state and changes from
/// the running app over a local socket. The MCP server has its own socket and access switch.
struct VBCtl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vbctl",
        abstract: "Control VirtualBuddy and its virtual machines.",
        discussion: """
        Enable command-line access (or MCP access for 'vbctl mcp') in VirtualBuddy Settings → Security. VirtualBuddy is opened in the \
        background when it isn't running.

        Use a virtual machine's name, UUID or bundle path. When exactly one virtual machine is booted, \
        you can use 'booted' instead, as in `vbctl status booted`.

        Exit codes: 1 failure, 3 command-line access unavailable, 4 not found or ambiguous, 5 wrong state, \
        6 guest app unavailable or feature unsupported, 7 timed out, 8 needs review or restricted by your organization, \
        9 busy, 10 reservation lost.
        """,
        subcommands: [
            MCP.self, List.self, Status.self, Library.self,
            Open.self, Start.self, Stop.self, Pause.self, Resume.self, Save.self,
            Guest.self, Tunnel.self, Display.self, Window.self, Input.self, Screenshot.self, WaitForScreen.self, ObserveScreen.self, RecordScreen.self, Share.self, Network.self, USB.self,
            Base.self, Create.self, Reset.self, Reserve.self, Renew.self, Release.self,
        ]
    )
}

// MARK: - Shared Arguments

struct ControlOptions: ParsableArguments {
    @Flag(name: .long, help: "Print the result as JSON.")
    var json = false

    @Flag(name: .shortAndLong, help: "Don't print progress or confirmations.")
    var quiet = false

    @Option(name: .long, help: ArgumentHelp("Give up waiting after this many seconds.", valueName: "seconds"))
    var timeout: Double?

    @Flag(name: .long, help: "Fail instead of opening VirtualBuddy when it isn't running.")
    var noLaunch = false

    @Option(help: ArgumentHelp("Reservation ID. Overrides VBCTL_RESERVATION.", valueName: "id"))
    var reservation: String?

    func reservationID(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> UUID? {
        guard let value = reservation ?? environment["VBCTL_RESERVATION"] else { return nil }
        guard let id = UUID(uuidString: value) else {
            throw ControlError(.reservationLost, "Pass a valid reservation ID with --reservation or VBCTL_RESERVATION.")
        }
        return id
    }

    func validate() throws {
        do { try ControlProtocol.validateTimeout(timeout) }
        catch { throw ValidationError(error.localizedDescription) }
    }

    /// Sends the command to the app and prints what it answers. Failures end the tool with the exit code that stands for them.
    @MainActor
    func run(_ command: ControlCommand, recordingURL: URL? = nil) async throws {
        do {
            if let recordingURL, FileManager.default.fileExists(atPath: recordingURL.path) {
                throw ControlError(.failure, "A file already exists at “\(recordingURL.path)”. Choose a new filename.")
            }
            let payload = try await ControlClient.perform(
                ControlRequest(command: command, reservationID: try reservationID(), timeout: timeout),
                launchingApp: !noLaunch,
                recordingURL: recordingURL,
                onEvent: { if !quiet && !json { Self.printError($0) } }
            )

            if json {
                print(try ControlOutput.json(payload))
            } else if case .screen(let screen) = payload {
                if let video = screen.media?.mp4 {
                    try FileHandle.standardOutput.write(contentsOf: video)
                } else if let png = screen.png {
                    try FileHandle.standardOutput.write(contentsOf: png)
                } else if screen.media != nil {
                    print(try ControlOutput.json(payload))
                } else if !screen.timedOut && !quiet {
                    print(ControlOutput.text(payload))
                }
            } else if !(quiet && ControlOutput.isConfirmation(payload)) {
                print(ControlOutput.text(payload))
            }

            if case .screen(let screen) = payload, screen.timedOut {
                throw ControlError(.timedOut, "Timed out waiting for the screen. Check the virtual machine’s window.")
            }

            if case .appearance(let appearance) = payload, let note = appearance.note, !quiet, !json {
                Self.printError(note)
            }
            // The command did what it could, but the tunnel isn't usable until someone reviews it.
            if case .tunnelChange(let change) = payload, change.outcome == "awaiting-review" {
                throw ExitCode(ControlError(.reviewRequired, "").exitCode)
            }
        } catch let error as ControlError {
            Self.printError(json ? ControlOutput.json(error) : "vbctl: \(error.message)")
            throw ExitCode(error.exitCode)
        }
    }

    static func printError(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}

struct MachineArgument: ParsableArguments {
    static let help = "The virtual machine's name, UUID or bundle path, or 'booted' if exactly one VM is booted."

    @Argument(help: ArgumentHelp(Self.help, valueName: "vm"))
    var machine: String

    var reference: String { VMReference.normalized(machine) }
}

extension TunnelSide: ExpressibleByArgument {
    init?(argument: String) { self.init(argument) }
}

extension ControlAppearanceChange: ExpressibleByArgument { }

extension WindowResize.Preset: EnumerableFlag {
    static func help(for value: Self) -> ArgumentHelp? {
        switch value {
        case .matchDisplay: "Match the configured display resolution in backing pixels (Pixel Accurate)."
        case .pointAccurate: "Use one host point per configured display pixel."
        case .fitScreen: "Fit the configured display's proportions to the available screen."
        }
    }
}

enum OnOff: String, ExpressibleByArgument, CaseIterable {
    case on, off
}

struct DisplaySize: ExpressibleByArgument {
    var width: Int
    var height: Int

    init?(argument: String) {
        let parts = argument.lowercased().split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
    }
}

// MARK: - App and Library

extension VBCtl {
    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List the virtual machines in the library.", aliases: ["ls"])

        @Flag(name: .long, help: "Only list virtual machines that are running.")
        var running = false

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.list(runningOnly: running)) }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show the status of VirtualBuddy, or of a virtual machine.")

        @Argument(help: ArgumentHelp("\(MachineArgument.help) Shows the app's status when left out.", valueName: "vm"))
        var machine: String?

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.status(vm: machine.map { VMReference.normalized($0) })) }
    }

    struct Library: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Open the library window.")

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.library) }
    }
}

// MARK: - Lifecycle

extension VBCtl {
    struct Open: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Open a virtual machine's window without starting it.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.open(vm: machine.reference)) }
    }

    struct Start: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Start a virtual machine.",
            discussion: "Restores a saved session or resumes a paused virtual machine. Returns once running unless you request a wait.",
            aliases: ["boot"]
        )

        @OptionGroup var machine: MachineArgument

        @Flag(name: .long, help: "Start in recovery mode.")
        var recovery = false

        @Flag(name: .long, help: "Start in DFU mode.")
        var dfu = false

        @Flag(name: .long, help: "Start from the install device.")
        var installDevice = false

        @Flag(name: .long, help: "Delete the saved state instead of continuing from it.")
        var discardSavedState = false

        @Flag(name: .long, help: "Keep the macOS guest’s clipboard separate for this run, including restores. Requires a new start if the VM is already sharing.")
        var noClipboard = false

        @Flag(help: "Start with the VM window in the Dock. Minimized screen capture requires macOS 27 or later.")
        var minimized = false

        @Flag(name: .long, help: "Wait until the VirtualBuddyGuest app in the virtual machine has connected.")
        var waitForGuest = false

        @Option(help: "Return status when running (default), or wait for a screen and print its fingerprint. Screen waits require View access.")
        var waitFor: AutomationRequest.StartupWait = .running

        @OptionGroup var screen: ScreenWaitOptions
        @OptionGroup var options: ControlOptions

        func validate() throws {
            if recovery && dfu { throw ValidationError("A virtual machine can start in recovery mode or in DFU mode, not both.") }
            if waitFor != .running {
                guard !dfu && !waitForGuest else { throw ValidationError("Choose a screen wait without --dfu or --wait-for-guest.") }
                try screen.validateOutput(options)
            } else if screen.screenshot {
                throw ValidationError("Use --screenshot with --wait-for display or --wait-for interactive.")
            }
        }

        var command: ControlCommand {
            let start = ControlStartOptions(
                recovery: recovery,
                dfu: dfu,
                installDevice: installDevice,
                discardSavedState: discardSavedState,
                noClipboard: noClipboard,
                minimized: minimized,
                waitForGuest: waitForGuest,
                waitFor: waitFor,
                screenshot: screen.screenshot
            )
            return .start(vm: machine.reference, options: start)
        }

        func run() async throws { try await options.run(command) }
    }

    struct Stop: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Shut down a virtual machine.",
            discussion: """
            The guest can refuse to shut down. Use --yes only on a trusted, unlocked macOS guest with an English desktop. \
            VirtualBuddy looks for the new power dialog and clicks Shut Down once. This requires Control permission. \
            Save prompts and other dialogs are left alone.
            """
        )

        @OptionGroup var machine: MachineArgument

        @Flag(name: .long, help: "Stop immediately, without giving the guest a chance to shut down. This can lose data.")
        var force = false

        @Flag(name: .long, help: "Wait until the virtual machine has shut down.")
        var wait = false

        @Flag(name: .shortAndLong, help: "Confirm the macOS power dialog and wait for shutdown (default timeout: \(ControlProtocol.shutdownTimeout) seconds). Incompatible with --force.")
        var yes = false

        @OptionGroup var options: ControlOptions

        func validate() throws {
            guard !force || !yes else { throw ValidationError("Choose either --yes or --force.") }
        }

        var command: ControlCommand { .stop(vm: machine.reference, force: force, wait: wait || yes, confirm: yes) }

        func run() async throws { try await options.run(command) }
    }

    struct Pause: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Pause a running virtual machine.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.pause(vm: machine.reference)) }
    }

    struct Resume: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Resume a paused virtual machine.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.resume(vm: machine.reference)) }
    }

    struct Save: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save a virtual machine's state and stop it.",
            discussion: "The next start continues from where it was saved."
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.save(vm: machine.reference)) }
    }
}

// MARK: - Guest

extension VBCtl {
    struct Guest: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Use features of the VirtualBuddyGuest app in a virtual machine.",
            subcommands: [GuestStatus.self, GuestInfo.self, GuestAppearance.self]
        )
    }

    struct GuestStatus: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Show whether the VirtualBuddyGuest app is connected."
        )

        @OptionGroup var machine: MachineArgument

        @Flag(name: .long, help: "Wait until the app has connected.")
        var wait = false

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.guestStatus(vm: machine.reference, wait: wait)) }
    }

    struct GuestInfo: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "info",
            abstract: "Show what the guest last reported about its system."
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.guestInfo(vm: machine.reference)) }
    }

    struct GuestAppearance: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "appearance",
            abstract: "Show or change whether the guest uses dark mode.",
            discussion: "`auto` makes the guest follow this Mac's appearance. Choosing an appearance stops it from doing that."
        )

        @OptionGroup var machine: MachineArgument

        @Argument(help: "The appearance to change to. Shows the current one when left out.")
        var appearance: ControlAppearanceChange?

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.guestAppearance(vm: machine.reference, change: appearance)) }
    }
}

// MARK: - Service Tunnels

extension VBCtl {
    struct Tunnel: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage service tunnels between this Mac and a virtual machine.",
            discussion: """
            An end of a tunnel is written as the side it's on and a TCP port or Unix socket path: host:8080, \
            guest:tcp6:8080, host:/tmp/service.sock. Ports are on the loopback interface.

            Tunnels are subject to the review chosen in VirtualBuddy Settings → Security. A tunnel that has to be \
            reviewed is never approved from the command line: it waits in VirtualBuddy, and the command exits with code 8.
            """,
            subcommands: [TunnelList.self, TunnelAdd.self, TunnelEnable.self, TunnelDisable.self, TunnelRemove.self, TunnelDecline.self]
        )
    }

    struct TunnelList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List a virtual machine's tunnels, and the ones waiting for review.",
            aliases: ["ls"]
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.tunnelList(vm: machine.reference)) }
    }

    struct TunnelAdd: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "add",
            abstract: "Add a tunnel that listens on one side and connects to a service on the other.",
            discussion: """
            vbctl tunnel add Sequoia host:8080 guest:80 lets this Mac reach the guest's port 80 at localhost:8080.
            vbctl tunnel add Sequoia guest:5432 host:5432 lets the guest reach a database running on this Mac.
            """
        )

        @OptionGroup var machine: MachineArgument

        @Argument(help: ArgumentHelp("Where the tunnel listens.", valueName: "listen"))
        var listen: TunnelSide

        @Argument(help: ArgumentHelp("The service the tunnel connects to, on the other side.", valueName: "destination"))
        var destination: TunnelSide

        @Flag(name: .long, help: "Wait until the tunnel has been reviewed in VirtualBuddy, if it has to be.")
        var wait = false

        @OptionGroup var options: ControlOptions

        func validate() throws {
            if listen.onHost == destination.onHost {
                throw ValidationError("One end of the tunnel has to be on the host and the other in the guest.")
            }
        }

        func run() async throws {
            try await options.run(.tunnelAdd(vm: machine.reference, listen: listen, destination: destination, wait: wait))
        }
    }

    struct TunnelReference: ParsableArguments {
        @Argument(help: ArgumentHelp("The end the tunnel listens on, such as host:8080, or the start of its ID.", valueName: "tunnel"))
        var tunnel: String
    }

    struct TunnelEnable: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "enable", abstract: "Turn a tunnel on.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var tunnel: TunnelReference
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.tunnelSetEnabled(vm: machine.reference, tunnel: tunnel.tunnel, enabled: true)) }
    }

    struct TunnelDisable: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "disable", abstract: "Turn a tunnel off without removing it.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var tunnel: TunnelReference
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.tunnelSetEnabled(vm: machine.reference, tunnel: tunnel.tunnel, enabled: false)) }
    }

    struct TunnelRemove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a tunnel.", aliases: ["rm"])

        @OptionGroup var machine: MachineArgument
        @OptionGroup var tunnel: TunnelReference
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.tunnelRemove(vm: machine.reference, tunnel: tunnel.tunnel)) }
    }

    struct TunnelDecline: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "decline", abstract: "Decline a tunnel that's waiting for review.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var tunnel: TunnelReference
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.tunnelDecline(vm: machine.reference, request: tunnel.tunnel)) }
    }
}

// MARK: - Live Settings

extension VBCtl {
    struct Display: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or change the display of a virtual machine.",
            discussion: "Changes apply to the running virtual machine right away, and are saved with it."
        )

        @OptionGroup var machine: MachineArgument

        @Option(name: .long, help: ArgumentHelp("The resolution in pixels, such as 1920x1080.", valueName: "widthxheight"))
        var size: DisplaySize?

        @Option(name: .long, help: "The pixel density, in pixels per inch.")
        var ppi: Int?

        @Option(name: .long, help: "Whether the display follows the size of the virtual machine's window.")
        var autoResize: OnOff?

        @OptionGroup var options: ControlOptions

        func run() async throws {
            let change = ControlDisplayChange(
                width: size?.width,
                height: size?.height,
                pixelsPerInch: ppi,
                automaticallyResizes: autoResize.map { $0 == .on }
            )
            try await options.run(.display(vm: machine.reference, change: change))
        }
    }

    struct Window: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show or resize an open virtual machine window.",
            discussion: """
            Sizes are in host points, excluding the toolbar. The result reflects window and screen limits.
            Resizing leaves display settings unchanged. If automatic resizing is on, the guest follows the window.
            """
        )

        @OptionGroup var machine: MachineArgument

        @Option(help: ArgumentHelp("The content size in points, such as 1280x720.", valueName: "widthxheight"))
        var size: DisplaySize?

        @Flag var preset: WindowResize.Preset?
        @Flag(help: "Minimize the VM window to the Dock.") var minimize = false
        @Flag(help: "Restore the VM window from the Dock.") var restore = false
        @OptionGroup var options: ControlOptions

        func validate() throws {
            if [size != nil, preset != nil, minimize, restore].filter({ $0 }).count > 1 {
                throw ValidationError("Choose one window size, sizing preset, --minimize or --restore.")
            }
        }

        var resize: WindowResize? {
            if let size { return .size(width: size.width, height: size.height) }
            return preset.map(WindowResize.preset)
        }

        func run() async throws {
            if minimize || restore {
                try await options.run(.setWindowMinimized(vm: machine.reference, minimized: minimize))
            } else {
                try await options.run(.window(vm: machine.reference, resize: resize))
            }
        }
    }

    struct Share: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage the folders shared with a running virtual machine.",
            subcommands: [ShareList.self, ShareAdd.self, ShareRemove.self]
        )
    }

    struct ShareList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the shared folders.", aliases: ["ls"])

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.shareList(vm: machine.reference)) }
    }

    struct FolderArgument: ParsableArguments {
        @Argument(help: ArgumentHelp("A folder on this Mac.", valueName: "path"), completion: .directory)
        var path: String

        /// The app runs in a different folder, so it gets the whole path.
        var absolutePath: String {
            let expanded = (path as NSString).expandingTildeInPath
            let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            return URL(fileURLWithPath: expanded, relativeTo: base).standardizedFileURL.path
        }
    }

    struct ShareAdd: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Share a folder with the virtual machine.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var folder: FolderArgument

        @Flag(name: .long, help: "Don't let the guest change the folder's contents.")
        var readOnly = false

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.shareAdd(vm: machine.reference, path: folder.absolutePath, readOnly: readOnly)) }
    }

    struct ShareRemove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Stop sharing a folder.", aliases: ["rm"])

        @OptionGroup var machine: MachineArgument
        @OptionGroup var folder: FolderArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.shareRemove(vm: machine.reference, path: folder.absolutePath)) }
    }

    struct Network: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage the network of a running virtual machine.",
            subcommands: [NetworkStatus.self, NetworkIP.self, NetworkWaitForSSH.self, NetworkReconnect.self, NetworkBridge.self]
        )
    }

    struct NetworkStatus: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Show the network devices, and the host interfaces a bridged device can use."
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.networkStatus(vm: machine.reference)) }
    }

    struct NetworkReconnect: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "reconnect", abstract: "Reconnect the network devices.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.networkReconnect(vm: machine.reference)) }
    }

    struct NetworkBridge: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bridge",
            abstract: "Bridge the virtual machine's network device onto another host interface."
        )

        @OptionGroup var machine: MachineArgument

        @Argument(help: ArgumentHelp("The identifier or name of a host interface, such as en0.", valueName: "interface"))
        var interface: String

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.networkBridge(vm: machine.reference, interface: interface)) }
    }

    struct USB: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "usb",
            abstract: "Attach USB devices connected to this Mac to a running virtual machine.",
            subcommands: [USBList.self, USBAttach.self, USBDetach.self]
        )
    }

    struct USBList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the USB devices that can be attached.", aliases: ["ls"])

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.usbList(vm: machine.reference)) }
    }

    struct USBDeviceArgument: ParsableArguments {
        @Argument(help: ArgumentHelp("The device's ID, vendor:product pair or name, as shown by `vbctl usb list`.", valueName: "device"))
        var device: String
    }

    struct USBAttach: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "attach", abstract: "Attach a USB device to the virtual machine.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var device: USBDeviceArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.usbSetAttached(vm: machine.reference, device: device.device, attached: true)) }
    }

    struct USBDetach: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "detach", abstract: "Detach a USB device from the virtual machine.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var device: USBDeviceArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.usbSetAttached(vm: machine.reference, device: device.device, attached: false)) }
    }
}

// MARK: - Base Images

extension VBCtl {
    struct Base: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Manage base images, which virtual machines are created from without copying their disk.",
            discussion: """
            A base image is a sealed copy of a virtual machine's disk. Every virtual machine created from it shares that \
            disk and only stores what it changes, so creating one is immediate and takes up little space.

            Creating base images, and virtual machines from them, requires macOS 27 or later.
            """,
            subcommands: [BaseList.self, BaseCreate.self]
        )
    }

    struct BaseList: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List the base images in the library.", aliases: ["ls"])

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.baseList) }
    }

    struct BaseCreate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "create",
            abstract: "Create a base image from a virtual machine.",
            discussion: """
            The virtual machine has to be a macOS guest that's shut down, without a saved state. It's left as it is.

            Every virtual machine created from the base image starts out with the same accounts, apps and settings.
            """
        )

        @OptionGroup var machine: MachineArgument

        @Option(name: .long, help: "The name of the base image. The virtual machine's name is used when left out.")
        var name: String?

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.baseCreate(vm: machine.reference, name: name)) }
    }

    struct Create: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a virtual machine from a base image.",
            discussion: """
            The new virtual machine has its own identity and shares the disk of the base image, storing only what it changes.

            vbctl create "CI Runner" --base Sequoia --start creates a virtual machine and starts it.
            """
        )

        @Argument(help: ArgumentHelp("The name of the new virtual machine.", valueName: "name"))
        var name: String

        @Option(name: .long, help: ArgumentHelp("The base image's name, UUID or bundle path.", valueName: "base"))
        var base: String

        @Flag(name: .long, help: "Start the virtual machine once it's created.")
        var start = false

        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.create(name: name, base: VMReference.normalized(base), start: start)) }
    }

    struct Reset: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Reset a virtual machine to the base image it was created from.",
            discussion: """
            Deletes everything the virtual machine has changed since it was created, including its saved state. \
            This can't be undone. The virtual machine has to be shut down.
            """
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.reset(vm: machine.reference)) }
    }
}
