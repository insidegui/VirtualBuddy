import Foundation
import MacDebugProtocol
import OSLog
import VirtualCore

/// Both endpoints use one bounded request per authenticated connection. The
/// decoders, peer requirements and authorization rules are specific to each.
@MainActor
final class LocalControlListener {
    private static let clientLimit = 16
    private let logger = Logger(for: LocalControlListener.self)
    private let socketURL: URL
    private let runtimeDirectory: URL
    private let peerRequirement: () throws -> DebugPeerRequirement
    private let serve: @MainActor (DebugSocket, UUID, audit_token_t) async -> Void
    private var listener: Task<Void, Never>?
    private var ownership: FileHandle?
    private var clients: [UUID: Task<Void, Never>] = [:]
    private var checks: [UUID: @MainActor () -> Bool] = [:]

    init(url: URL, runtime: URL, peer: @escaping () throws -> DebugPeerRequirement,
         serve: @escaping @MainActor (DebugSocket, UUID, audit_token_t) async -> Void) {
        socketURL = url
        runtimeDirectory = runtime
        peerRequirement = peer
        self.serve = serve
    }

    func monitor(_ id: UUID, check: @escaping @MainActor () -> Bool) {
        checks[id] = check
    }

    func reauthorize() {
        for (id, check) in checks where !check() { clients[id]?.cancel() }
    }

    var isListening: Bool { listener != nil }

    func start() throws {
        guard listener == nil else { return }
        try DebugSocket.prepareRuntime(at: runtimeDirectory)
        // A second copy (including a hosted test runner) must never unlink the
        // live app's socket. The OS releases this lock even if the owner crashes.
        let descriptor = open(socketURL.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EACCES) }
        let lock = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EADDRINUSE) }
        let peer = try peerRequirement()
        unlink(socketURL.path)
        let server = try DebugSocket.unix(socketURL, listening: true)
        ownership = lock
        logger.notice("Accepting local automation connections")
        listener = Task { [weak self] in
            var delay = Duration.milliseconds(50)
            while !Task.isCancelled {
                do {
                    let socket = try await server.accept(timeout: -1) { _, _ in }
                    guard !Task.isCancelled else { return socket.stop() }
                    self?.accept(socket, from: peer)
                    delay = .milliseconds(50)
                } catch is CancellationError {
                    break
                } catch {
                    self?.logger.error("Could not accept a local automation connection: \(error.localizedDescription, privacy: .public)")
                    try? await Task.sleep(for: delay)
                    delay = min(delay * 2, .seconds(1))
                }
            }
        }
    }

    /// Closes the socket and drops every connection, including commands that are waiting for something.
    func stop() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
        checks.removeAll()
        unlink(socketURL.path)
        ownership = nil
        logger.notice("No longer accepting local automation connections")
    }

    private func accept(_ socket: DebugSocket, from peer: DebugPeerRequirement) {
        guard clients.count < Self.clientLimit else {
            logger.error("Refused a local automation connection because too many are open")
            return socket.stop()
        }
        let id = UUID()
        clients[id] = Task { [weak self] in
            do {
                let token = try socket.requirePeer(peer)
                if !Task.isCancelled { await self?.serve(socket, id, token) }
            } catch {
                self?.logger.error("Refused a local automation connection from an unauthorized process")
            }
            socket.stop()
            self?.checks[id] = nil
            self?.clients[id] = nil
        }
    }

    /// Cancel ongoing work when the client goes away, including while the reply is being written.
    static func whileConnected(to socket: DebugSocket, onInput: (@MainActor (UInt8) -> Bool)? = nil,
                               perform: @escaping @MainActor () async -> Void) async {
        let work = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await perform()
        }
        let watcher = Task {
            if let byte = try? await socket.read(upTo: 1).first, onInput?(byte) == true {
                // One accepted control byte leaves the connection open for the
                // reply. A disconnect or any more input still cancels the work.
                _ = try? await socket.read(upTo: 1)
            }
            work.cancel()
        }
        defer { watcher.cancel() }
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }
}
