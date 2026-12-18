import Foundation

struct GuestNetworkAddress: Encodable, Sendable {
    let uuid: UUID
    let macAddress: String
    let address: String
    let source = "dhcp"
    let leaseExpiresAt: Date
    let observedAt: Date
    let port: UInt16?
    let sshIdentificationReceived: Bool?
}

/// The app owns VM identity. File access and traffic to the guest stay in the calling tool.
struct GuestNetworkDiscovery: Sendable {
    typealias Instant = ContinuousClock.Instant
    typealias Snapshot = @Sendable (_ vm: String, _ mac: String?, _ launch: Bool) async throws -> ControlNetworkSnapshot

    var snapshot: Snapshot = liveSnapshot(reservationID: nil)

    static func liveSnapshot(reservationID: UUID?) -> Snapshot {
        { vm, mac, launch in
            let request = ControlRequest(command: .networkSnapshot(vm: vm, mac: mac), reservationID: reservationID)
            guard case .networkSnapshot(let value) = try await ControlClient.perform(request, launchingApp: launch, onEvent: { _ in }) else {
                throw ControlError(.incompatibleVersion, "VirtualBuddy didn't return a network snapshot.")
            }
            return value
        }
    }

    var lease: @Sendable (String) throws -> DHCPLease = { try DHCPLease.lookup(mac: $0) }
    var route: @Sendable (String, String) throws -> GuestRoute = { try GuestRoute.resolve(address: $0, mac: $1) }
    var probe: @Sendable (String, GuestRoute, UInt16, Instant) async throws -> Void = {
        try await SSHProbe.check(address: $0, route: $1, port: $2, until: $3)
    }

    @concurrent func resolve(
        vm: String, mac: String?, launch: Bool, wait: Bool, port: UInt16?, timeout: Double
    ) async throws -> GuestNetworkAddress {
        let deadline = Instant.now.advanced(by: .seconds(timeout))
        let target = try await current(vm: vm, mac: mac, launch: launch, until: deadline)
        var delay = Duration.milliseconds(250)
        while true {
            try Task.checkCancellation()
            do {
                var binding = try lease(target.macAddress)
                let bridge = try route(binding.address, target.macAddress)
                if let port {
                    let attempt = min(deadline, Instant.now.advanced(by: .seconds(2)))
                    try await probe(binding.address, bridge, port, attempt)
                    let latest = try lease(target.macAddress)
                    guard latest.address == binding.address, try route(latest.address, target.macAddress) == bridge else {
                        throw NetworkPending("The DHCP address or route changed during the SSH check.")
                    }
                    binding = latest
                }
                try await revalidate(target, until: deadline)
                let now = Date()
                guard binding.expiresAt > now else { throw NetworkPending("The DHCP lease expired during discovery.") }
                return GuestNetworkAddress(
                    uuid: target.uuid, macAddress: target.macAddress, address: binding.address,
                    leaseExpiresAt: binding.expiresAt, observedAt: now, port: port,
                    sshIdentificationReceived: port == nil ? nil : true
                )
            } catch let pending as NetworkPending {
                guard wait else { throw pending.reason }
                let retry = min(deadline, Instant.now.advanced(by: delay))
                try await Task.sleep(until: retry)
                guard Instant.now < deadline else {
                    throw ControlError(.timedOut, "Timed out waiting for the guest network. \(pending.reason.message)")
                }
                try await revalidate(target, until: deadline)
                delay = min(delay * 2, .seconds(1))
            }
        }
    }

    private func revalidate(_ target: ControlNetworkSnapshot, until deadline: Instant) async throws {
        let live = try await current(vm: target.uuid.uuidString, mac: target.macAddress, launch: false, until: deadline)
        guard live == target else {
            throw ControlError(.invalidState, "The virtual machine restarted or its network adapter changed during discovery.")
        }
    }

    /// Also bound app launch and replies to the same deadline as the lease and SSH waits.
    private func current(vm: String, mac: String?, launch: Bool, until deadline: Instant) async throws -> ControlNetworkSnapshot {
        let timeout = ControlError(.timedOut, "Timed out checking the virtual machine's network state.")
        guard Instant.now < deadline else { throw timeout }
        return try await withThrowingTaskGroup(of: ControlNetworkSnapshot.self) { group in
            group.addTask { try await snapshot(vm, mac, launch) }
            group.addTask {
                try await Task.sleep(until: deadline)
                throw timeout
            }
            defer { group.cancelAll() }
            guard let value = try await group.next(), Instant.now < deadline else { throw timeout }
            return value
        }
    }
}
