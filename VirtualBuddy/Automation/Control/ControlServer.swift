import Foundation
import MacDebugProtocol
import VirtualCore

/// Answers the `vbctl` command-line tool over a Unix socket that only exists while command-line access is on.
///
/// Every connection has to come from this app's own executable, which is what the tool is. The kernel records
/// the audit token of the process that connected, and the code it identifies is checked against the app's own
/// designated requirement, so nothing else can speak to the socket even though it's in a folder the user can reach.
///
/// That check establishes what's on the other end, not who started it: anything running as the user can run the tool.
/// It's why the socket is opt-in, and why no command can approve a service tunnel or change a security setting.
@MainActor
final class ControlServer {
    typealias SendReply = @MainActor (ControlPayload) async throws -> Void
    typealias Handler = @MainActor (ControlRequest, _ recording: VMInteractionService.FileRecording?,
                                    _ report: @escaping ControlRequestHandler.Report, _ reply: @escaping SendReply) async throws -> Void
    typealias PermissionCheck = @MainActor () -> Bool

    private let socketURL: URL
    private let runtimeDirectory: URL
    private let authorize: @MainActor () throws -> Void
    private let handler: Handler
    private let permissionCheck: @MainActor (ControlRequest) -> PermissionCheck

    private lazy var listener = LocalControlListener(
        url: socketURL, runtime: runtimeDirectory, peer: DebugPeerRequirement.currentApplication
    ) { [weak self] socket, id, _ in
        await self?.serve(socket, id: id)
    }

    init(
        socketURL: URL = ControlProtocol.socketURL,
        runtimeDirectory: URL = ControlProtocol.runtimeDirectory,
        permissionCheck: @escaping @MainActor (ControlRequest) -> PermissionCheck = { _ in { true } },
        authorize: @escaping @MainActor () throws -> Void,
        handler: @escaping Handler
    ) {
        self.socketURL = socketURL
        self.runtimeDirectory = runtimeDirectory
        self.permissionCheck = permissionCheck
        self.authorize = authorize
        self.handler = handler
    }

    var isListening: Bool { listener.isListening }
    func start() throws { try listener.start() }
    func stop() { listener.stop() }
    func reauthorize() { listener.reauthorize() }

    private func serve(_ socket: DebugSocket, id: UUID) async {
        do {
            let request = try await receiveRequest(from: socket)
            try authorize()
            guard request.version == ControlProtocol.version else {
                throw ControlError(.incompatibleVersion, "vbctl and the running copy of VirtualBuddy are different versions. Quit and reopen VirtualBuddy, then try again.")
            }
            try ControlProtocol.validateTimeout(request.timeout)
            // Bind Ctrl+C to this request even before capture starts. Never
            // resolve a name or "booted" again to finish a recording.
            let recording: VMInteractionService.FileRecording? = if case .recordToFile = request.command { .init() } else { nil }
            await LocalControlListener.whileConnected(to: socket, onInput: { byte in
                guard byte == ControlProtocol.finishRecordingByte, let recording else { return false }
                recording.finishRequested = true
                return true
            }) { [self] in
                do {
                    let check = permissionCheck(request)
                    listener.monitor(id, check: check)
                    try await handler(request, recording, { message in
                        try? await socket.send(ControlReply.event(message))
                    }, { [self] payload in
                        try Task.checkCancellation()
                        if case .recording(let movie) = payload {
                            guard let file = movie.contents, (1...ControlRecording.byteLimit).contains(movie.byteCount) else {
                                throw ControlError(.failure, "Invalid screen recording.")
                            }
                            try authorize()
                            guard check() else { throw ControlError(.accessDisabled, "Screen access was revoked.") }
                            try await socket.send(ControlReply.success(payload))
                            do {
                                try await withTaskCancellationHandler {
                                    try await Self.sendRecording(file, count: movie.byteCount, to: socket, authorized: check)
                                } onCancel: {
                                    socket.stop()
                                }
                            } catch {
                                // After the header, a JSON error would be mistaken for movie bytes.
                                socket.stop()
                                throw error
                            }
                        } else if case .screen(var screen) = payload {
                            try authorize()
                            guard check() else { throw ControlError(.accessDisabled, "Screen access was revoked.") }
                            let png = screen.png
                            screen.png = nil
                            let media = try screen.media?.detachBytes()
                            try await socket.send(ControlReply.screen(screen, byteCount: png?.count ?? 0))
                            if let png { try await socket.write(png) }
                            if let media { try await socket.write(media) }
                        } else {
                            try await socket.send(ControlReply.success(payload))
                        }
                    })
                } catch {
                    await sendFailure(error, to: socket)
                }
            }
        } catch {
            await sendFailure(error, to: socket)
        }
    }

    @concurrent private static func sendRecording(_ file: FileHandle, count: Int, to socket: DebugSocket,
                                                  authorized: PermissionCheck) async throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try file.read(upToCount: min(remaining, ControlRecording.chunkSize)), !bytes.isEmpty,
                  await authorized() else { throw CancellationError() }
            try await socket.write(bytes)
            remaining -= bytes.count
        }
    }

    private func sendFailure(_ error: Error, to socket: DebugSocket) async {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        let failure = error as? ControlError ?? ControlError(.failure, error.localizedDescription)
        try? await socket.send(ControlReply.failure(failure))
    }

    private func receiveRequest(from socket: DebugSocket) async throws -> ControlRequest {
        do {
            return try await socket.receive(ControlRequest.self, within: .seconds(10))
        } catch is DecodingError {
            throw ControlError(.incompatibleVersion, "This version of VirtualBuddy doesn’t recognize the command. Quit and reopen VirtualBuddy, then try again.")
        }
    }
}
