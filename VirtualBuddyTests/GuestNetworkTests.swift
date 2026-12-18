import ArgumentParser
import Darwin
import Foundation
import Network
import os
import Testing
@testable import VirtualBuddy
@testable import VirtualCore

struct GuestNetworkTests {
    private let mac = "02:0A:00:0B:0C:FF"
    private let ip = "192.0.2.12"
    private let now = Date(timeIntervalSince1970: 100)

    @Test func commandArguments() throws {
        let ip = try VBCtl.NetworkIP.parse(["VM", "--mac", "2:a:0:B:c:ff", "--wait", "--json", "--timeout", "10"])
        #expect(ip.target.mac == mac)
        #expect(ip.wait && ip.target.options.json)
        #expect(ip.target.options.timeout == 10)
        #expect(try !VBCtl.NetworkIP.parse(["VM"]).wait)
        #expect(try VBCtl.NetworkWaitForSSH.parse(["VM"]).port == 22)
        #expect(try VBCtl.NetworkWaitForSSH.parse(["VM", "--port", "2222"]).port == 2222)
        #expect(throws: Error.self) { try VBCtl.NetworkWaitForSSH.parse(["VM", "--port", "0"]) }
        #expect(throws: Error.self) { try VBCtl.NetworkWaitForSSH.parse(["VM", "--port", "65536"]) }
        #expect(throws: Error.self) { try VBCtl.NetworkIP.parse(["VM", "--mac", "1:2:3:4:5:aaa"]) }
        #expect(throws: Error.self) { try VBCtl.NetworkIP.parse(["VM", "--timeout", "-1"]) }
    }

    @MainActor @Test func selectsOnlyAttachedNATDevices() throws {
        let nat = VMLiveNetwork.Device(macAddress: mac, isAttached: true, isNAT: true)
        let other = VMLiveNetwork.Device(macAddress: "02:00:00:00:00:01", isAttached: true, isNAT: true)
        let bridge = VMLiveNetwork.Device(macAddress: other.macAddress, isAttached: true, isNAT: false)
        let detached = VMLiveNetwork.Device(macAddress: mac, isAttached: false, isNAT: false)
        #expect(try ControlRequestHandler.natDevice(in: [bridge, nat], mac: nil) == 1)
        #expect(try ControlRequestHandler.natDevice(in: [nat, other], mac: mac) == 0)
        for (devices, selection, code) in [
            ([nat, other], nil, ControlError.Code.ambiguous),
            ([other, bridge], other.macAddress, .ambiguous),
            ([nat, nat], mac, .ambiguous),
            ([bridge], nil, .unsupported),
            ([detached], nil, .invalidState),
            ([other], mac, .notFound)
        ] {
            let error = #expect(throws: ControlError.self) {
                _ = try ControlRequestHandler.natDevice(in: devices, mac: selection)
            }
            #expect(error?.code == code)
        }
    }

    private func record(_ address: String = "192.0.2.12", hw: String = "1,2:a:0:b:c:ff", expiry: String = "0x80") -> String {
        "{\n\tip_address=\(address)\n\tname=ignored=value\n\thw_address=\(hw)\n\tlease=\(expiry)\n}\n"
    }

    @Test func leaseSelectionUsesMACAndExpiryInEitherOrder() throws {
        let expired = record("192.0.2.18", expiry: "0x64")
        let live = record(hw: "1,\(mac)")
        for text in [expired + live + record(expiry: "0x78"), record(expiry: "0x78") + live + expired] {
            let lease = try DHCPLease.resolve(mac: mac, in: text, now: now)
            #expect(lease.address == ip)
            #expect(lease.expiresAt == Date(timeIntervalSince1970: 128))
        }
    }

    @Test func staleAndAmbiguousBindingsNeverWin() {
        for text in [
            "", record(expiry: "0x64"), record(hw: "ff,2:a:0:b:c:ff"),
            record() + "{\n", record().replacingOccurrences(of: "}", with: "ip_address=192.0.2.3\n}"),
            record(expiry: "invalid"), record("127.0.0.1"), record("::1"), record("224.0.0.1"),
            record("169.254.1.1"), record("192.0.2.1%en0"), record("192.0.2.1\0"),
            record() + record("192.0.2.16"), record() + record(hw: "1,2:0:0:0:0:1")
        ] {
            #expect(throws: NetworkPending.self) { try DHCPLease.resolve(mac: mac, in: text, now: now) }
        }
    }

    @Test func onlyUniqueDirectBridgeAddressesAreEligible() throws {
        func interface(_ name: String, active: Bool = true) -> GuestRoute.Interface {
            .init(name: name, address: 0xc0000201, mask: 0xffffff00, active: active)
        }
        let bridge = interface("bridge142")
        #expect(try GuestRoute.bridge(for: 0xc000020c, among: [bridge, interface("en0", active: false)]) == bridge.name)
        for interfaces in [[bridge, interface("bridge19")], [bridge, interface("utun7")], [interface("en0")], []] {
            #expect(throws: NetworkPending.self) { try GuestRoute.bridge(for: 0xc000020c, among: interfaces) }
        }
        for address: UInt32 in [0xc0000200, 0xc0000201, 0xc00002ff, 0xc0000301] {
            #expect(throws: NetworkPending.self) { try GuestRoute.bridge(for: address, among: [bridge]) }
        }
    }

    private func routeRecord(index: UInt16 = 4, neighbor: [UInt8]? = nil) -> Data {
        var header = rt_msghdr()
        header.rtm_version = UInt8(RTM_VERSION)
        header.rtm_index = index
        header.rtm_flags = RTF_UP
        header.rtm_addrs = RTA_DST | RTA_GATEWAY
        var fields = Data([16, UInt8(AF_INET), 0, 0, 192, 0, 2, neighbor == nil ? 0 : 12] + Array(repeating: 0, count: 8))
        if let neighbor {
            header.rtm_flags |= RTF_HOST | RTF_LLINFO
            fields += Data([16, UInt8(AF_LINK), 0, 0, 6, 2, 6, 0, 65, 66] + neighbor)
        } else {
            header.rtm_addrs |= RTA_NETMASK
            fields += Data([8, UInt8(AF_LINK), 0, 0, 6, 0, 0, 0, 7, 0, 0, 0, 255, 255, 255, 0])
        }
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + fields.count)
        return withUnsafeBytes(of: header) { Data($0) } + fields
    }

    @Test func routeAndARPChecks() throws {
        let route = GuestRoute(interface: "bridge142", index: 4)
        let direct = routeRecord()
        let conflict = routeRecord(neighbor: [2, 1, 2, 3, 4, 5])
        try route.check(ip: 0xc000020c, mac: mac, table: direct)
        try route.check(ip: 0xc000020c, mac: mac, table: direct + routeRecord(neighbor: [2, 10, 0, 11, 12, 255]))
        for table in [direct + conflict, conflict + direct, direct + routeRecord(index: 5), Data(direct.dropLast()), Data()] {
            #expect(throws: NetworkPending.self) { try route.check(ip: 0xc000020c, mac: mac, table: table) }
        }
    }

    @Test func identificationCanSpanReadsAndFollowAPreamble() throws {
        var reader = SSHIdentification()
        #expect(try !reader.receive(Data("Welcome\r\nSS".utf8)))
        #expect(try !reader.receive(Data("H-2.0-OpenSSH_10.0 comment\r".utf8)))
        #expect(try reader.receive(Data([10, 0, 0, 1])))
        var longest = SSHIdentification()
        #expect(try longest.receive(Data(("SSH-2.0-" + String(repeating: "s", count: 245) + "\r\n").utf8)))
    }

    @Test func malformedIdentificationsAreRejected() {
        for text in ["SSH-2.0-\r\n", "SSH-2.0- version\r\n", "SSH-1.5-old\r\n", "SSH-2.0-s\n",
                     "SSH-2.0-a\0b\r\n", "SSH-2.0-" + String(repeating: "s", count: 246) + "\r\n",
                     String(repeating: "a", count: 8193)] {
            var reader = SSHIdentification()
            #expect(throws: NetworkPending.self) { try reader.receive(Data(text.utf8)) }
        }
    }

    @Test func lookupReturnsOnlyPublicFieldsAndRechecksTheSession() async throws {
        let target = ControlNetworkSnapshot(uuid: UUID(), instanceID: UUID(), index: 1, macAddress: mac)
        let address = ip
        let discovery = GuestNetworkDiscovery(
            snapshot: { reference, requestedMAC, launch in
                #expect(reference == (launch ? "VM" : target.uuid.uuidString))
                #expect(requestedMAC == (launch ? nil : target.macAddress))
                return target
            },
            lease: { _ in DHCPLease(address: address, expiresAt: .distantFuture) },
            route: { _, _ in GuestRoute(interface: "bridge123", index: 4) },
            probe: { _, _, _, _ in Issue.record("Passive lookup opened a connection" as Comment) }
        )
        let result = try await discovery.resolve(vm: "VM", mac: nil, launch: true, wait: false, port: nil, timeout: 2)
        #expect(result.address == address)
        let json = try ControlOutput.json(result)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(fields.keys) == ["uuid", "macAddress", "address", "source", "leaseExpiresAt", "observedAt"])
        #expect(fields["macAddress"] as? String == mac)
        #expect(fields["source"] as? String == "dhcp")
    }

    @Test func changedLeaseRequiresAnotherSSHProbe() async throws {
        let target = ControlNetworkSnapshot(uuid: UUID(), instanceID: UUID(), index: 1, macAddress: mac)
        let probes = OSAllocatedUnfairLock(initialState: [String]())
        let discovery = GuestNetworkDiscovery(
            snapshot: { _, _, _ in target },
            lease: { _ in
                let address = probes.withLock { $0.isEmpty ? "192.0.2.12" : "192.0.2.13" }
                return DHCPLease(address: address, expiresAt: .distantFuture)
            },
            route: { _, _ in GuestRoute(interface: "bridge123", index: 4) },
            probe: { address, _, port, _ in
                #expect(port == 2222)
                probes.withLock { $0.append(address) }
            }
        )
        let result = try await discovery.resolve(vm: "VM", mac: nil, launch: false, wait: true, port: 2222, timeout: 3)
        #expect(result.address == "192.0.2.13")
        #expect(result.port == 2222)
        #expect(result.sshIdentificationReceived == true)
        #expect(probes.withLock { $0 } == ["192.0.2.12", "192.0.2.13"])
    }

    @Test func restartAfterIdentificationInvalidatesTheResult() async {
        let uuid = UUID()
        let address = mac
        let discovery = GuestNetworkDiscovery(
            snapshot: { _, _, _ in ControlNetworkSnapshot(uuid: uuid, instanceID: UUID(), index: 0, macAddress: address) },
            lease: { _ in DHCPLease(address: "192.0.2.12", expiresAt: .distantFuture) },
            route: { _, _ in GuestRoute(interface: "bridge123", index: 4) },
            probe: { _, _, _, _ in }
        )
        let failure = await #expect(throws: ControlError.self) {
            try await discovery.resolve(vm: "VM", mac: nil, launch: false, wait: true, port: 22, timeout: 2)
        }
        #expect(failure?.code == .invalidState)
    }

    @Test func timeoutKeepsLastStageAndImmediateLookupDoesNotWait() async {
        let target = ControlNetworkSnapshot(uuid: UUID(), instanceID: UUID(), index: 0, macAddress: mac)
        let discovery = GuestNetworkDiscovery(
            snapshot: { _, _, _ in target },
            lease: { _ in throw NetworkPending("Missing DHCP lease.") }
        )
        let immediate = await #expect(throws: ControlError.self) {
            try await discovery.resolve(vm: "VM", mac: nil, launch: false, wait: false, port: nil, timeout: 2)
        }
        #expect(immediate?.code == .notFound)
        let waited = await #expect(throws: ControlError.self) {
            try await discovery.resolve(vm: "VM", mac: nil, launch: false, wait: true, port: 22, timeout: 0.1)
        }
        #expect(waited?.code == .timedOut)
        #expect(waited?.message.contains("Missing DHCP lease.") == true)
    }

    @Test func controlSocketWaitIsBounded() async {
        let discovery = GuestNetworkDiscovery(snapshot: { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            throw ControlError(.failure, "The deadline should interrupt the request.")
        })
        let failure = await #expect(throws: ControlError.self) {
            try await discovery.resolve(vm: "VM", mac: nil, launch: false, wait: true, port: 22, timeout: 0.05)
        }
        #expect(failure?.code == .timedOut)
    }

    enum Service: Sendable { case ssh, http, silent }

    @Test(arguments: [Service.ssh, .http, .silent])
    func probeReadsAScopedLoopbackConnection(service: Service) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        let queue = DispatchQueue(label: "GuestNetworkTests.loopback")
        let server = OSAllocatedUnfairLock<NWConnection?>(initialState: nil)
        listener.stateUpdateHandler = { continuation.yield($0) }
        listener.newConnectionHandler = { peer in
            server.withLock { $0 = peer }
            peer.start(queue: queue)
            guard service != .silent else { return }
            let response = service == .ssh ? "Welcome\r\nSSH-2.0-local\r\n" : "HTTP/1.1 200 OK\r\n\r\n"
            peer.send(content: Data(response.utf8), completion: .contentProcessed { _ in peer.cancel() })
        }
        listener.start(queue: queue)
        defer {
            listener.cancel()
            server.withLock { $0?.cancel() }
            continuation.finish()
        }
        for await state in states {
            switch state {
            case .ready:
                let port = try #require(listener.port)
                let loopback = GuestRoute(interface: "lo0", index: if_nametoindex("lo0"))
                let deadline = ContinuousClock.now + (service == .silent ? .milliseconds(500) : .seconds(3))
                if service == .ssh {
                    try await SSHProbe.check(address: "127.0.0.1", route: loopback, port: port.rawValue, until: deadline)
                } else {
                    let failure = await #expect(throws: NetworkPending.self) {
                        try await SSHProbe.check(address: "127.0.0.1", route: loopback, port: port.rawValue, until: deadline)
                    }
                    #expect(failure?.reason.message.contains("SSH identification") == true)
                }
                return
            case .failed(let error), .waiting(let error): throw error
            case .cancelled: throw CancellationError()
            default: continue
            }
        }
        throw CancellationError()
    }
}
