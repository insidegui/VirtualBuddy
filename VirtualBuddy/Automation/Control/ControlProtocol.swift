import Foundation
import VirtualCore
import VirtualWormhole

/// What `vbctl` and the app say to each other over the control socket.
///
/// Both ends are the same executable, so the types below only have to agree with themselves. The version is there
/// for the one case where they don't: a tool from an updated app talking to a copy of the app that's still running.
enum ControlProtocol {
    static let version = 12

    /// A file recorder can send ETX once after its request and still read the complete reply.
    static let finishRecordingByte: UInt8 = 0x03

    /// Includes Vision's first recognition pass after launching the app.
    static let shutdownTimeout = 120

    /// A day. A command that should wait for as long as the tool runs leaves the timeout out.
    static let maximumTimeout: Double = 86_400

    /// The app checks this for every request, because a timeout that can't be represented as a duration would stop the app.
    static func validateTimeout(_ value: Double?) throws {
        guard let value else { return }
        guard value.isFinite, value > 0, value <= maximumTimeout else {
            throw ControlError(.failure, "Use a timeout greater than zero and up to \(Int(maximumTimeout)) seconds, or leave it out to wait indefinitely.")
        }
    }

    static let screenshotByteLimit = 128 * 1024 * 1024

    /// The socket's folder is in `/tmp` because Darwin limits the length of Unix-domain socket addresses.
    static var runtimeDirectory: URL { URL(fileURLWithPath: "/private/tmp/vbctl-\(getuid())") }

    /// Named after the app's bundle identifier, so that differently signed builds of the app don't answer each other's tools.
    static var socketURL: URL {
        runtimeDirectory.appendingPathComponent((Bundle.main.bundleIdentifier ?? "codes.rambo.VirtualBuddy") + ".sock")
    }
}

struct ControlRequest: Codable, Sendable {
    var version = ControlProtocol.version
    var command: ControlCommand
    var reservationID: UUID?
    /// How long the app waits for what the command is waiting for, in seconds. Without one it waits until the tool goes away.
    var timeout: Double?
}

enum ControlCommand: Codable, Sendable {
    case list(runningOnly: Bool)
    case status(vm: String?)
    case library

    case open(vm: String)
    case start(vm: String, options: ControlStartOptions)
    case stop(vm: String, force: Bool, wait: Bool, confirm: Bool)
    case pause(vm: String)
    case resume(vm: String)
    case save(vm: String)

    case guestStatus(vm: String, wait: Bool)
    case guestInfo(vm: String)
    case guestAppearance(vm: String, change: ControlAppearanceChange?)

    case tunnelList(vm: String)
    case tunnelAdd(vm: String, listen: TunnelSide, destination: TunnelSide, wait: Bool)
    case tunnelSetEnabled(vm: String, tunnel: String, enabled: Bool)
    case tunnelRemove(vm: String, tunnel: String)
    case tunnelDecline(vm: String, request: String)

    case display(vm: String, change: ControlDisplayChange)
    case window(vm: String, resize: WindowResize?)
    case setWindowMinimized(vm: String, minimized: Bool)
    case input(vm: String, action: VMInput, observe: InputObservation? = nil, screenshot: Bool = false)
    case capture(vm: String, request: ScreenCaptureRequest, showCursor: Bool = true)
    case recordToFile(vm: String, duration: Int, fps: Int, showCursor: Bool = true)
    case finishRecording(vm: String)
    case screenshot(vm: String, fingerprintOnly: Bool = false)
    case waitForScreen(vm: String, condition: AutomationRequest.ScreenCondition, screenshot: Bool)

    case shareList(vm: String)
    case shareAdd(vm: String, path: String, readOnly: Bool)
    case shareRemove(vm: String, path: String)

    case networkStatus(vm: String)
    case networkSnapshot(vm: String, mac: String?)
    case networkReconnect(vm: String)
    case networkBridge(vm: String, interface: String)

    case usbList(vm: String)
    case usbSetAttached(vm: String, device: String, attached: Bool)

    case baseList
    case baseCreate(vm: String, name: String?)
    case create(name: String, base: String, start: Bool)
    case reset(vm: String)

    case reserve(candidates: [String], base: String?, create: Bool, ttl: Int, requestID: UUID)
    case renew
    case release(keep: Bool, trash: UUID?)

    var target: String? {
        switch self {
        case .status(let vm): vm
        case .open(let vm), .start(let vm, _), .stop(let vm, _, _, _), .pause(let vm), .resume(let vm), .save(let vm),
             .guestStatus(let vm, _), .guestInfo(let vm), .guestAppearance(let vm, _),
             .tunnelList(let vm), .tunnelAdd(let vm, _, _, _), .tunnelSetEnabled(let vm, _, _),
             .tunnelRemove(let vm, _), .tunnelDecline(let vm, _), .display(let vm, _), .window(let vm, _), .setWindowMinimized(let vm, _),
             .input(let vm, _, _, _), .capture(let vm, _, _), .screenshot(let vm, _), .waitForScreen(let vm, _, _),
             .recordToFile(let vm, _, _, _), .finishRecording(let vm),
             .shareList(let vm), .shareAdd(let vm, _, _), .shareRemove(let vm, _), .networkStatus(let vm),
             .networkSnapshot(let vm, _), .networkReconnect(let vm), .networkBridge(let vm, _),
             .usbList(let vm), .usbSetAttached(let vm, _, _), .baseCreate(let vm, _), .reset(let vm): vm
        case .list, .library, .baseList, .create, .reserve, .renew, .release: nil
        }
    }
}

struct ControlStartOptions: Codable, Sendable {
    var recovery = false
    var dfu = false
    var installDevice = false
    var discardSavedState = false
    var noClipboard = false
    var minimized = false
    var waitForGuest = false
    var waitFor: AutomationRequest.StartupWait = .running
    var screenshot = false

    var waitsForScreen: Bool { waitFor != .running }
}

enum ControlAppearanceChange: String, Codable, Sendable, CaseIterable {
    case dark, light, toggle
    /// Follows the host's appearance.
    case auto
}

enum ControlReply: Codable, Sendable {
    /// Progress while a command waits. Any number of these come before the result.
    case event(String)
    /// The optional PNG comes first, then frames and video. A control message is limited to 1 MiB.
    case screen(ControlScreen, byteCount: Int)
    case success(ControlPayload)
    case failure(ControlError)
}

struct ControlError: LocalizedError, Codable, Sendable, Equatable {
    /// Stable identifiers: scripts see them in `--json` output, and each one maps to an exit code.
    enum Code: String, Codable, Sendable, CaseIterable {
        case failure
        case accessDisabled
        case unreachable
        case incompatibleVersion
        case notFound
        case ambiguous
        case invalidState
        case guestUnavailable
        case unsupported
        case timedOut
        case reviewRequired
        case restrictedByOrganization
        case busy
        case reservationLost
    }

    var code: Code
    var message: String

    init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    var errorDescription: String? { message }

    var exitCode: Int32 {
        switch code {
        case .failure: 1
        case .accessDisabled, .unreachable, .incompatibleVersion: 3
        case .notFound, .ambiguous: 4
        case .invalidState: 5
        case .guestUnavailable, .unsupported: 6
        case .timedOut: 7
        case .reviewRequired, .restrictedByOrganization: 8
        case .busy: 9
        case .reservationLost: 10
        }
    }
}

enum ControlPayload: Codable, Sendable {
    case screen(ControlScreen)
    case recording(ControlRecording)
    case message(String)
    case reservation(VMReservation)
    case machines([ControlMachine])
    case machine(ControlMachineDetail)
    case app(ControlAppStatus)
    case guest(ControlGuestStatus)
    case guestInfo(ControlGuestInfo)
    case appearance(ControlAppearance)
    case tunnels(ControlTunnels)
    case tunnelChange(ControlTunnelChange)
    case display(ControlDisplay)
    case window(WindowDimensions)
    case shares([ControlShare])
    case network(ControlNetwork)
    case networkSnapshot(ControlNetworkSnapshot)
    case usb([ControlUSBDevice])
    case baseImages([ControlBaseImage])
    case baseImage(ControlBaseImage)
}

/// Only the CLI receives a file transfer. Neither the app's scratch path nor
/// the caller's destination is part of the protocol.
struct ControlRecording: Codable, Sendable {
    static let durationRange = 1...1800
    static let frameRate = 1...60
    static let defaultFPS = 30
    static let byteLimit = 1024 * 1024 * 1024
    static let chunkSize = 256 * 1024

    let width: Int
    let height: Int
    let startedAt: Date
    let duration: Double
    let fps: Int
    let byteCount: Int
    var contents: FileHandle?

    enum CodingKeys: CodingKey {
        case width, height, startedAt, duration, fps, byteCount
    }
}

struct ControlScreen: Codable, Sendable {
    var width: Int?
    var height: Int?
    var fingerprint: UUID?
    var timedOut: Bool
    var guestAppConnected: Bool
    var readiness: AutomationMachine.Readiness
    var readinessSource: AutomationMachine.ReadinessSource?
    /// Only attached locally. The socket carries the image outside the JSON envelope.
    var png: Data?
    var media: ScreenMedia?
}

struct ControlMachine: Codable, Sendable {
    var name: String
    var uuid: UUID
    var path: String
    var system: String
    var state: String
    /// What the state is in the middle of, such as the step of a save.
    var detail: String?
    /// `nil` when the guest can't run the guest app.
    var guest: String?
    var osVersion: String?
    /// The base image that the virtual machine was created from, for the ones that were.
    var baseImage: String?
    var baseUUID: UUID?
    var reserved = false
    var reservationExpiresAt: Date?
    var clipboardSharingEnabled: Bool
}

struct ControlMachineDetail: Codable, Sendable {
    var machine: ControlMachine
    var recordingToFile: Bool?
    var guestInfo: ControlGuestInfo?
    var appearance: ControlAppearance?
    var display: ControlDisplay?
    var tunnelCount: Int
    var pendingTunnelCount: Int
}

struct ControlAppStatus: Codable, Sendable {
    var version: String
    var build: String
    var libraryPath: String
    var machineCount: Int
    var active: [ControlMachine]
}

struct ControlGuestStatus: Codable, Sendable {
    var status: String
    var appVersion: String?
}

struct ControlGuestInfo: Codable, Sendable {
    /// When the guest last reported this, by the host's clock.
    var reportedAt: Date
    var osVersion: String
    var osBuild: String?
    var kernelVersion: String?
    var computerName: String?
    var architecture: String?
    var processorCount: Int?
    var memoryBytes: UInt64?
    var bootDate: Date?
    var guestAppVersion: String?
    var guestAppBuild: String?
    var systemIntegrityProtection: String?
}

struct ControlAppearance: Codable, Sendable {
    /// `nil` until a connected guest reports its appearance.
    var darkMode: Bool?
    var followsHost: Bool
    /// Set when a change also turned off following the host.
    var note: String?
}

struct ControlTunnel: Codable, Sendable {
    var id: UUID
    var listen: String
    var destination: String
    var enabled: Bool
    var status: String?
}

struct ControlTunnels: Codable, Sendable {
    /// `approved`, `needs-review`, `none` or `unavailable`.
    var review: String
    var detail: String?
    var tunnels: [ControlTunnel]
    /// Tunnels waiting for the user to review them in the app.
    var pending: [ControlTunnel]
}

struct ControlTunnelChange: Codable, Sendable {
    /// `added`, `awaiting-review`, `enabled`, `disabled`, `removed` or `declined`.
    var outcome: String
    var tunnel: ControlTunnel
}

struct ControlShare: Codable, Sendable {
    var path: String
    var name: String
    var readOnly: Bool
    var enabled: Bool
}

/// A single attached NAT device. The instance ID changes on every boot, even when the MAC is reused.
struct ControlNetworkSnapshot: Codable, Sendable, Equatable {
    let uuid: UUID
    let instanceID: UUID
    let index: Int
    let macAddress: String
}

struct ControlNetwork: Codable, Sendable {
    struct Device: Codable, Sendable {
        var name: String
        var kind: String
        var macAddress: String
    }

    struct Interface: Codable, Sendable {
        var id: String
        var name: String
        var active: Bool
    }

    var devices: [Device]
    /// Host interfaces that a bridged device can use.
    var bridgeInterfaces: [Interface]
    var canChangeBridgeInterface: Bool
}

struct ControlUSBDevice: Codable, Sendable {
    var id: String
    var name: String
    var vendorID: String
    var productID: String
    var attached: Bool
    var error: String?
}

struct ControlBaseImage: Codable, Sendable {
    var name: String
    var uuid: UUID
    var path: String
    var system: String
    var osVersion: String?
    var created: Date
    /// The name of the virtual machine that the base image was created from.
    var source: String
    /// The capacity of the disk that every virtual machine created from the base image starts out with.
    var diskBytes: UInt64
    /// What the base image takes up on this Mac, which the virtual machines created from it share.
    var allocatedBytes: UInt64?
    /// The virtual machines in the library that were created from the base image.
    var virtualMachines: [String]
}

// MARK: - Tunnel Endpoints

/// One end of a service tunnel as it's written on the command line: `host:8080`, `guest:tcp6:8080` or `host:/tmp/service.sock`.
struct TunnelSide: Codable, Sendable, Equatable, CustomStringConvertible {
    var onHost: Bool
    var endpoint: TunnelEndpoint

    init(onHost: Bool, endpoint: TunnelEndpoint) {
        self.onHost = onHost
        self.endpoint = endpoint
    }

    init?(_ text: String) {
        guard let separator = text.firstIndex(of: ":") else { return nil }
        switch text[..<separator].lowercased() {
        case "host": onHost = true
        case "guest": onHost = false
        default: return nil
        }

        let address = String(text[text.index(after: separator)...])
        let endpoint: TunnelEndpoint
        if address.hasPrefix("/") {
            endpoint = .unix(address)
        } else if address.lowercased().hasPrefix("tcp6:"), let port = UInt16(address.dropFirst(5)) {
            endpoint = .tcp6(port)
        } else if address.lowercased().hasPrefix("tcp:"), let port = UInt16(address.dropFirst(4)) {
            endpoint = .tcp(port)
        } else if let port = UInt16(address) {
            endpoint = .tcp(port)
        } else {
            return nil
        }

        guard endpoint.isValid else { return nil }
        self.endpoint = endpoint
    }

    var description: String {
        let side = onHost ? "host" : "guest"
        switch endpoint {
        case .tcp(let port): return "\(side):\(port)"
        case .tcp6(let port): return "\(side):tcp6:\(port)"
        case .unix(let path): return "\(side):\(path)"
        }
    }
}

extension ServiceTunnel {
    /// A tunnel always connects the two sides, so its ends have to be on different ones.
    init?(listen: TunnelSide, destination: TunnelSide) {
        guard listen.onHost != destination.onHost else { return nil }
        self.init(listensOnHost: listen.onHost, listener: listen.endpoint, destination: destination.endpoint)
    }

    var listenSide: TunnelSide { TunnelSide(onHost: listensOnHost, endpoint: listener) }
    var destinationSide: TunnelSide { TunnelSide(onHost: !listensOnHost, endpoint: destination) }

    /// Finds the tunnel a command-line argument refers to: the start of its identifier, or the end it listens on.
    static func resolve(_ reference: String, in tunnels: [ServiceTunnel]) throws -> ServiceTunnel {
        let matches: [ServiceTunnel]
        if let side = TunnelSide(reference) {
            matches = tunnels.filter { $0.listenSide == side }
        } else {
            let prefix = reference.uppercased()
            guard prefix.count >= 4 else {
                throw ControlError(.notFound, "\"\(reference)\" isn't a tunnel. Use the end it listens on, such as host:8080, or at least four characters of its identifier.")
            }
            matches = tunnels.filter { $0.id.uuidString.hasPrefix(prefix) }
        }
        guard let match = matches.first else { throw ControlError(.notFound, "There's no service tunnel matching \"\(reference)\".") }
        guard matches.count == 1 else { throw ControlError(.ambiguous, "More than one service tunnel matches \"\(reference)\". Use more of its identifier.") }
        return match
    }
}

// MARK: - Virtual Machine References

/// Finds the virtual machine a command-line argument refers to: its name, its identifier or the path of its bundle.
enum VMReference {
    static func resolve<Machine>(
        _ reference: String,
        in machines: [Machine],
        name: (Machine) -> String,
        uuid: (Machine) -> UUID,
        path: (Machine) -> String
    ) throws -> Machine {
        let matches = matches(for: reference, in: machines, name: name, uuid: uuid, path: path)

        guard let match = matches.first else {
            throw ControlError(.notFound, "There's no virtual machine matching \"\(reference)\" in the library. Run `vbctl list` to see the ones there are.")
        }
        guard matches.count == 1 else {
            let candidates = matches.map(path).sorted().joined(separator: "\n  ")
            throw ControlError(.ambiguous, "More than one virtual machine matches \"\(reference)\". Use the path of the one you mean:\n  \(candidates)")
        }
        return match
    }

    /// Everything the argument could refer to. Anything with a slash is a path, and an identifier is only tried when nothing has it for a name.
    fileprivate static func matches<Item>(
        for reference: String,
        in items: [Item],
        name: (Item) -> String,
        uuid: (Item) -> UUID,
        path: (Item) -> String
    ) -> [Item] {
        if reference.contains("/") {
            let target = URL(fileURLWithPath: reference).standardizedFileURL.resolvingSymlinksInPath().path
            return items.filter { URL(fileURLWithPath: path($0)).standardizedFileURL.resolvingSymlinksInPath().path == target }
        }

        let named = items.filter { name($0).caseInsensitiveCompare(reference) == .orderedSame }
        if named.isEmpty, let identifier = UUID(uuidString: reference) {
            return items.filter { uuid($0) == identifier }
        }
        return named
    }

    /// What the tool sends for an argument: paths are made absolute, because the app runs in a different folder.
    static func normalized(_ argument: String, relativeTo directory: String = FileManager.default.currentDirectoryPath) -> String {
        guard argument.contains("/") else { return argument }
        let expanded = (argument as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: directory, isDirectory: true)).standardizedFileURL.path
    }
}

// MARK: - Base Image References

/// Finds the base image a command-line argument refers to, the same way a virtual machine is found.
enum BaseImageReference {
    static func resolve<Image>(
        _ reference: String,
        in images: [Image],
        name: (Image) -> String,
        uuid: (Image) -> UUID,
        path: (Image) -> String
    ) throws -> Image {
        let matches = VMReference.matches(for: reference, in: images, name: name, uuid: uuid, path: path)

        guard let match = matches.first else {
            throw ControlError(.notFound, "There's no base image matching \"\(reference)\" in the library. Run `vbctl base list` to see the ones there are.")
        }
        guard matches.count == 1 else {
            let candidates = matches.map(path).sorted().joined(separator: "\n  ")
            throw ControlError(.ambiguous, "More than one base image matches \"\(reference)\". Use the path of the one you mean:\n  \(candidates)")
        }
        return match
    }
}
