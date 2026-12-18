import Foundation
import Network

/// Incrementally read RFC 4253 section 4.2. Discard preamble lines and never display remote bytes.
struct SSHIdentification {
    private var line = [UInt8]()
    private var count = 0

    mutating func receive(_ data: Data) throws -> Bool {
        let invalid = NetworkPending("The service didn't send a valid SSH-2 identification.")
        for byte in data {
            count += 1
            guard byte != 0, count <= 8192 else { throw invalid }
            line.append(byte)
            guard byte == 10 else { continue }
            guard line.starts(with: "SSH-".utf8) else {
                line.removeAll(keepingCapacity: true)
                continue
            }
            let prefix = "SSH-2.0-".utf8
            guard line.count <= 255, line.suffix(2) == [13, 10], line.starts(with: prefix) else { throw invalid }
            let version = line.dropFirst(prefix.count).dropLast(2)
            let software = version.prefix(while: { $0 != 32 })
            guard !version.contains(13), !software.isEmpty, software.allSatisfy({ (33...126).contains($0) }) else {
                throw invalid
            }
            return true
        }
        return false
    }
}

enum SSHProbe {
    private enum Event: Sendable {
        case state(NWConnection.State)
        case read(Data?, Bool, NWError?)
        case timeout
    }

    static func check(address: String, route: GuestRoute, port: UInt16, until deadline: ContinuousClock.Instant) async throws {
        guard let ip = IPv4Address("\(address)%\(route.interface)"),
              let interface = ip.interface, interface.index == route.index else {
            throw NetworkPending("The guest bridge changed before the SSH connection.")
        }
        guard let port = NWEndpoint.Port(rawValue: port), port.rawValue != 0 else {
            throw ControlError(.failure, "Use an SSH port between 1 and 65535.")
        }
        let parameters = NWParameters.tcp
        parameters.requiredInterface = interface
        parameters.preferNoProxies = true
        let connection = NWConnection(host: .ipv4(ip), port: port, using: parameters)
        try await read(from: connection, until: deadline)
    }

    private static func read(from connection: NWConnection, until deadline: ContinuousClock.Instant) async throws {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        let timer = Task {
            try await Task.sleep(until: deadline)
            continuation.yield(.timeout)
        }
        defer {
            timer.cancel()
            connection.cancel()
            continuation.finish()
        }

        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, complete, error in
                continuation.yield(.read(data, complete, error))
            }
        }

        func failure(_ error: NWError) -> Error {
            if connection.currentPath?.unsatisfiedReason == .localNetworkDenied ||
                error == .posix(.EPERM) || error == .posix(.EACCES) {
                return ControlError(.failure, "Access to the guest network was denied. Check Local Network access and the calling tool's sandbox.")
            }
            if error == .posix(.ECONNREFUSED) {
                return NetworkPending("The guest refused the TCP connection. Check Remote Login and the SSH port.")
            }
            return NetworkPending("TCP connection to the guest failed. \(error.localizedDescription)")
        }

        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw NetworkPending("Waiting for the guest's TCP port.") }
        connection.stateUpdateHandler = { continuation.yield(.state($0)) }
        connection.start(queue: .global(qos: .userInitiated))
        var connected = false
        var identification = SSHIdentification()
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .state(.ready):
                connected = true
                receive()
            case .state(.waiting(let error)), .state(.failed(let error)):
                throw failure(error)
            case .read(let data, let complete, let error):
                if let data, try identification.receive(data) { return }
                if let error { throw failure(error) }
                if complete { throw NetworkPending("The guest closed the connection before sending an SSH identification.") }
                receive()
            case .timeout:
                throw NetworkPending(connected ? "Waiting for SSH identification." : "Waiting for the guest's TCP port.")
            case .state(.cancelled):
                throw CancellationError()
            default:
                break
            }
        }
        throw CancellationError()
    }
}
