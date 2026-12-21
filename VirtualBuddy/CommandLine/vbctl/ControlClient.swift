import AppKit
import MacDebugProtocol
import VirtualCore

/// The command-line tool's end of the control socket.
enum ControlClient {
    /// The app this tool is part of. The tool is the app's executable under another name,
    /// possibly reached through a link somewhere in the user's `PATH`.
    static var applicationURL: URL {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return Bundle.main.bundleURL }
        // VirtualBuddy.app/Contents/MacOS/VirtualBuddy
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? bundle : Bundle.main.bundleURL
    }

    /// Sends a command to the app and returns what it answered, opening the app first if it has to.
    @MainActor
    static func perform(
        _ request: ControlRequest,
        launchingApp: Bool,
        recordingURL: URL? = nil,
        onEvent: @escaping @MainActor (String) -> Void
    ) async throws -> ControlPayload {
        do {
            return try await send(request, launchingApp: launchingApp, recordingURL: recordingURL, onEvent: onEvent)
        } catch let error as ControlError where error.code == .unreachable {
            // Only acquisition has a request ID that survives a lost reply.
            guard case .reserve = request.command else { throw error }
            return try await send(request, launchingApp: launchingApp, onEvent: onEvent)
        }
    }

    @MainActor
    private static func send(_ request: ControlRequest, launchingApp: Bool, recordingURL: URL? = nil,
                             onEvent: @escaping @MainActor (String) -> Void) async throws -> ControlPayload {
        let connection = try await connect(launchingApp: launchingApp)
        defer { connection.close() }

        do {
            try await connection.send(request)
            // Install only after the request is on the wire, before reporting
            // progress. Keep SIGINT handled through the final file rename.
            let interrupt: RecordingInterrupt? = if case .recordToFile = request.command {
                RecordingInterrupt(connection: connection, onEvent: onEvent)
            } else { nil }
            defer { interrupt?.stop() }
            while true {
                switch try await connection.receive() {
                case .event(let message): onEvent(message)
                case .screen(var screen, let count):
                    if count != 0 { screen.png = try await connection.readScreenData(byteCount: count) }
                    if let count = try screen.media?.validatedByteCount() {
                        let bytes = try await connection.readScreenData(byteCount: count)
                        try screen.media?.attachBytes(bytes)
                    }
                    return .screen(screen)
                case .success(.recording(let movie)):
                    guard case .recordToFile = request.command, let recordingURL else {
                        throw ControlError(.failure, "Unexpected screen recording.")
                    }
                    try await connection.saveRecording(movie, to: recordingURL)
                    return .recording(movie)
                case .success(let payload): return payload
                case .failure(let error): throw error
                }
            }
        } catch let error as ControlError {
            throw error
        } catch is DecodingError {
            throw ControlError(.incompatibleVersion, "vbctl and the running copy of VirtualBuddy are different versions. Quit and reopen VirtualBuddy, then try again.")
        } catch {
            throw ControlError(.unreachable, "Lost the connection to VirtualBuddy. Command-line access may have been turned off, or the app quit.")
        }
    }

    @MainActor
    private static func connect(launchingApp: Bool) async throws -> ControlConnection {
        let url = ControlProtocol.socketURL
        if let connection = try ControlConnection.open(url) { return connection }

        // The socket only exists while command-line access is on, so there's nothing to wait for when it's off.
        if CommandLineAccess.isDisabledByOrganization {
            throw ControlError(.accessDisabled, "Command-line access is disabled by your organization.")
        }
        guard CommandLineAccess.isEnabled else {
            throw ControlError(.accessDisabled, "Command-line access is turned off. Enable it in VirtualBuddy Settings → Security.")
        }

        var app = runningApplication
        if app == nil {
            guard launchingApp else { throw ControlError(.unreachable, "VirtualBuddy isn't running.") }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do {
                app = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            } catch {
                throw ControlError(.unreachable, "Couldn't open VirtualBuddy. \(error.localizedDescription)")
            }
        }

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while true {
            if let connection = try ControlConnection.open(url) { return connection }
            guard app?.isTerminated != true else { throw ControlError(.unreachable, "VirtualBuddy quit before it answered.") }
            guard ContinuousClock.now < deadline else {
                throw ControlError(.unreachable, "VirtualBuddy isn't accepting command-line connections. Make sure command-line access is enabled in VirtualBuddy Settings → Security.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static var runningApplication: NSRunningApplication? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let current = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first { $0.processIdentifier != current && !$0.isTerminated }
    }
}

/// Ctrl+C ends capture once. Further interrupts during encoding and transfer
/// mustn't tear down the connection that will receive the movie.
@MainActor
private final class RecordingInterrupt {
    private let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    private let previous = Darwin.signal(SIGINT, SIG_IGN)

    init(connection: ControlConnection, onEvent: @escaping @MainActor (String) -> Void) {
        source.setEventHandler { [weak self] in
            guard let self, !source.isCancelled else { return }
            source.cancel()
            onEvent("Finishing recording…")
            Task {
                // The app may already have closed its end after sending the
                // movie. The original reply determines whether saving succeeded.
                try? await connection.requestRecordingFinish()
            }
        }
        source.activate()
    }

    func stop() {
        source.cancel()
        Darwin.signal(SIGINT, previous)
    }
}

/// A connection to the app's control socket, from the side that asks.
final class ControlConnection: Sendable {
    private let socket: DebugSocket

    private init(_ socket: DebugSocket) { self.socket = socket }

    /// Connects to the socket, or returns `nil` when nothing is listening there.
    ///
    /// What comes back decides what the tool reports and does next, so whatever answers has to be the app itself.
    static func open(_ url: URL) throws -> ControlConnection? {
        guard let socket = try? DebugSocket.unix(url, listening: false) else { return nil }
        do {
            try socket.requirePeer(.currentApplication())
        } catch {
            socket.stop()
            throw ControlError(.unreachable, "Couldn't verify that VirtualBuddy is what answered. Quit and reopen VirtualBuddy, then try again.")
        }
        return ControlConnection(socket)
    }

    func send<Message: Encodable>(_ message: Message) async throws {
        try await socket.send(message)
    }

    func receive() async throws -> ControlReply {
        try await socket.receive(ControlReply.self)
    }

    func requestRecordingFinish() async throws {
        try await socket.write(Data([ControlProtocol.finishRecordingByte]))
    }

    func readScreenData(byteCount: Int) async throws -> Data {
        guard (1...ControlProtocol.screenshotByteLimit).contains(byteCount) else { throw POSIXError(.EMSGSIZE) }
        return try await socket.readScreenData(count: byteCount)
    }

    /// Keep partial transfers private. Publish the file only after the complete
    /// movie arrives, without replacing a file created while capture was running.
    @concurrent func saveRecording(_ movie: ControlRecording, to destination: URL) async throws {
        guard (1...ControlRecording.byteLimit).contains(movie.byteCount) else {
            throw ControlError(.failure, "Invalid recording size.")
        }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".vbctl-\(UUID().uuidString).mp4")
        let descriptor = Darwin.open(temporary.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ControlError(.failure, "Couldn’t create the recording in the destination folder.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            var remaining = movie.byteCount
            while remaining > 0 {
                try Task.checkCancellation()
                let chunk = try await socket.read(upTo: min(remaining, ControlRecording.chunkSize))
                guard !chunk.isEmpty else { throw ControlError(.unreachable, "The recording transfer was interrupted.") }
                try file.write(contentsOf: chunk)
                remaining -= chunk.count
            }
            try file.close()
            try Task.checkCancellation()
            guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        } catch let error as ControlError {
            throw error
        } catch {
            throw ControlError(.failure, "Couldn’t save the recording to “\(destination.path)”. \(error.localizedDescription)")
        }
    }

    func close() { socket.stop() }
}
