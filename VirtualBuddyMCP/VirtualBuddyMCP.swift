import AppKit
import MacDebugProtocol
import MCP

@main
struct VirtualBuddyMCP {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do {
            var args = CommandLine.arguments.dropFirst()
            var vm: UUID?
            if args.first == "--vm" {
                args = args.dropFirst()
                guard let value = args.first, let id = UUID(uuidString: value) else {
                    throw AutomationFailure("Enter the virtual machine’s UUID.")
                }
                vm = id
                args = args.dropFirst()
            }
            let noLaunch = args.first == "--no-launch"
            guard args.count == (noLaunch ? 1 : 0) else { throw AutomationFailure("Use vbctl mcp --help for usage.") }

            let client = try HostConnection(launch: !noLaunch)
            let server = Server(name: "VirtualBuddy", version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
            try await AutomationTools.register(on: server, client: client, vm: vm)
            try await server.start(transport: StdioTransport(maximumMessageLength: 1 << 20))
            try await server.waitUntilFinished()
        } catch {
            let message = (error as? AutomationFailure)?.message ?? "Unable to start or maintain the MCP connection."
            FileHandle.standardError.write(Data("VirtualBuddy: \(message)\n".utf8))
            exit(1)
        }
    }
}

struct HostConnection: Sendable {
    private let endpoint: AutomationEndpoint
    private let launch: Bool

    init(launch: Bool) throws {
        endpoint = try AutomationEndpoint(role: .helper)
        self.launch = launch
    }

    private func open() throws -> DebugSocket? {
        guard let socket = try? DebugSocket.unix(endpoint.url, listening: false) else { return nil }
        do {
            try socket.requirePeer(endpoint.peer)
            return socket
        } catch {
            socket.stop()
            throw AutomationFailure("Could not verify the running copy of VirtualBuddy.")
        }
    }

    @MainActor
    private func connect() async throws -> DebugSocket {
        if let socket = try open() { return socket }
        let unavailable = AutomationFailure("Check that the correct copy of VirtualBuddy is running and MCP access is on in Security settings.")
        let shouldLaunch = NSRunningApplication.runningApplications(withBundleIdentifier: endpoint.hostID).isEmpty
        if shouldLaunch {
            guard launch, let executable = Bundle.main.executableURL else { throw unavailable }
            let app = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            guard app.pathExtension == "app" else { throw unavailable }
            try endpoint.peer.validateExecutable(at: app)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(shouldLaunch ? 15 : 3))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            if let socket = try open() { return socket }
        }
        throw unavailable
    }

    func call(_ request: AutomationRequest) async throws -> CallTool.Result {
        do {
            try Task.checkCancellation()
            let socket = try await connect()
            defer { socket.stop() }
            try await socket.send(request)
            // Startup can itself take time (for example, when restoring a saved session).
            let extra: Int
            switch request.action {
            case .start(_, let timeout), .waitForScreen(_, let timeout): extra = timeout
            default: extra = 0
            }
            let reply = try await socket.receive(AutomationReply.self, within: .seconds(120 + extra))
            let output: Value
            var image: Data?
            switch reply {
            case .failure(let message): throw AutomationFailure(message)
            case .machines(let machines): output = ["machines": try Value(encoding: machines)]
            case .status(let machine): output = try Value(encoding: machine)
            case .screen(let machine, let metadata, let timedOut):
                guard case .object(var fields) = try Value(encoding: machine) else {
                    throw AutomationFailure("Invalid virtual machine status.")
                }
                fields["timedOut"] = .bool(timedOut)
                guard let metadata else {
                    output = .object(fields)
                    break
                }
                guard (1...AutomationImage.byteLimit).contains(metadata.byteCount) else {
                    throw AutomationFailure("Invalid screenshot size.")
                }
                guard case .object(let frame) = try Value(encoding: metadata) else {
                    throw AutomationFailure("Invalid screenshot metadata.")
                }
                fields.merge(frame) { _, new in new }
                output = .object(fields)
                var data = Data()
                while data.count < metadata.byteCount {
                    let chunk = try await socket.read(upTo: min(256 * 1024, metadata.byteCount - data.count))
                    guard !chunk.isEmpty else { throw AutomationFailure("Incomplete screenshot.") }
                    data.append(chunk)
                }
                image = data
            }
            try Task.checkCancellation()
            var content: [ContentBlock] = [.text(String(decoding: try JSONEncoder().encode(output), as: UTF8.self))]
            if case .shutdown = request.action {
                content.append(.text("Shutdown requested. The guest may ask for confirmation. Check vm_status and take a screenshot if it remains running."))
            }
            if case .screen(_, _, true) = reply {
                content.append(.text("The wait timed out. Inspect the screen for prompts or call wait_for_screen again. If there’s no image, check that the window is open and isn’t minimized."))
            }
            if let image { content.append(.image(image, mimeType: "image/png")) }
            return .init(content: content, structuredContent: output)
        } catch let error as AutomationFailure {
            throw error
        } catch {
            try Task.checkCancellation()
            throw AutomationFailure("VirtualBuddy disconnected. Some actions may have completed. Check access and status before retrying.")
        }
    }
}
