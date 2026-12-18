import Darwin
import Foundation

/// A DHCP lease is host-wide. Constrain the destination to a directly connected bridge before
/// opening a socket, even when another route to that address exists (for example, over a VPN).
struct GuestRoute: Sendable, Equatable {
    let interface: String
    let index: UInt32

    struct Interface {
        let name: String
        let address: UInt32
        let mask: UInt32
        let active: Bool

        var isBridge: Bool {
            let suffix = name.dropFirst("bridge".count)
            return name.hasPrefix("bridge") && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
    }

    static func resolve(address: String, mac: String) throws -> GuestRoute {
        guard let ip = DHCPLease.ipv4(address) else { throw ControlError(.failure, "Invalid guest IPv4 address.") }
        let name = try bridge(for: ip, among: interfaces())
        let index = if_nametoindex(name)
        guard index != 0 else { throw NetworkPending("The guest network interface disappeared.") }
        let route = GuestRoute(interface: name, index: index)
        try route.check(ip: ip, mac: mac, table: routingTable())
        return route
    }

    static func bridge(for ip: UInt32, among interfaces: [Interface]) throws -> String {
        guard !interfaces.contains(where: { $0.address == ip }) else {
            throw NetworkPending("The leased address belongs to this Mac.", code: .ambiguous)
        }
        var matches = Set<String>()
        for interface in interfaces where interface.active && interface.mask != 0 {
            let network = interface.address & interface.mask
            guard ip & interface.mask == network else { continue }
            guard interface.isBridge, ip != network, ip != (network | ~interface.mask) else {
                throw NetworkPending("The leased address doesn't have a unique guest network route.", code: .ambiguous)
            }
            matches.insert(interface.name)
        }
        guard let match = matches.first else { throw NetworkPending("No active bridge reaches the leased address.") }
        guard matches.count == 1 else { throw NetworkPending("Multiple bridges reach the leased address.", code: .ambiguous) }
        return match
    }

    private static func interfaces() throws -> [Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { throw ControlError(.failure, "Can't read the host's network interfaces.") }
        defer { freeifaddrs(first) }
        var interfaces = [Interface]()
        var next = first
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
                  let mask = entry.ifa_netmask else { continue }
            let flags = UInt32(IFF_UP | IFF_RUNNING)
            interfaces.append(Interface(
                name: String(cString: entry.ifa_name),
                address: ipv4Value(UnsafeRawBufferPointer(start: address, count: Int(address.pointee.sa_len))),
                mask: ipv4Value(UnsafeRawBufferPointer(start: mask, count: Int(mask.pointee.sa_len))),
                active: entry.ifa_flags & flags == flags
            ))
        }
        return interfaces
    }

    /// The address starts after sin_len, sin_family and sin_port. Darwin can omit trailing
    /// zero bytes from netmasks, so don't read an entire sockaddr_in from a short record.
    private static func ipv4Value(_ address: some Collection<UInt8>) -> UInt32 {
        var result: UInt32 = 0
        for (offset, byte) in address.dropFirst(4).prefix(4).enumerated() {
            result |= UInt32(byte) << (24 - 8 * offset)
        }
        return result
    }

    private static func routingTable() throws -> Data {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size <= 16 * 1024 * 1024 else {
            throw ControlError(.failure, "Can't read the host's IPv4 routes.")
        }
        size += 4096
        var table = Data(count: size)
        guard table.withUnsafeMutableBytes({ sysctl(&mib, 6, $0.baseAddress, &size, nil, 0) }) == 0 else {
            if errno == ENOMEM { throw NetworkPending("The host's routing table changed during discovery.") }
            throw ControlError(.failure, "Can't read the host's IPv4 routes.")
        }
        table.count = size
        return table
    }

    /// Darwin stores a variable-length series of 4-byte-aligned sockaddrs after each rt_msghdr.
    /// Only retain routing evidence for the requested IP. An empty ARP cache is normal at boot.
    func check(ip: UInt32, mac: String, table: Data) throws {
        let incomplete = NetworkPending("The host's IPv4 routing information is incomplete.")
        let headerSize = MemoryLayout<rt_msghdr>.size
        var offset = 0
        var bestPrefix = -1
        var direct = false
        while offset < table.count {
            guard table.count - offset >= headerSize else { throw incomplete }
            let header = table.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self) }
            let end = offset + Int(header.rtm_msglen)
            guard end <= table.count, end >= offset + headerSize, header.rtm_version == RTM_VERSION else { throw incomplete }
            var cursor = offset + headerSize
            offset = end
            let flags = header.rtm_flags
            guard flags & RTF_UP != 0 else { continue }

            func field(_ slot: Int32) throws -> Data.SubSequence {
                guard header.rtm_addrs & (1 << slot) != 0 else { return Data() }
                guard cursor < end else { throw incomplete }
                let length = Int(table[cursor])
                let start = cursor
                cursor += max(4, (length + 3) & ~3)
                guard cursor <= end else { throw incomplete }
                return table[start..<(start + length)]
            }
            let destination = try field(RTAX_DST)
            guard destination.count >= 8, destination[destination.startIndex + 1] == AF_INET else { continue }
            let network = Self.ipv4Value(destination)
            let gateway = try field(RTAX_GATEWAY)
            let netmask = try field(RTAX_NETMASK)
            let sameInterface = UInt32(header.rtm_index) == index
            if flags & RTF_LLINFO != 0 {
                // sockaddr_dl's address immediately follows its variable-length interface name.
                if sameInterface && network == ip, let observed = Self.ethernetAddress(gateway), observed != mac {
                    throw NetworkPending("The ARP entry for the leased address belongs to another MAC.", code: .ambiguous)
                }
                continue
            }
            let mask: UInt32 = flags & RTF_HOST != 0 ? .max : Self.ipv4Value(netmask)
            let prefix = mask.nonzeroBitCount
            guard prefix > 0, prefix >= bestPrefix, (ip & mask) == (network & mask) else { continue }
            let usable = sameInterface && flags & (RTF_GATEWAY | RTF_REJECT | RTF_BLACKHOLE) == 0
            direct = prefix > bestPrefix ? usable : direct && usable
            bestPrefix = prefix
        }
        guard direct else { throw NetworkPending("No unambiguous direct IPv4 route to the guest bridge.") }
    }

    private static func ethernetAddress(_ link: Data.SubSequence) -> String? {
        let start = link.startIndex
        guard link.count >= 8, link[start + 1] == AF_LINK, link[start + 6] == 6 else { return nil }
        let bytes = link.dropFirst(8 + Int(link[start + 5])).prefix(6)
        guard bytes.count == 6, bytes.contains(where: { $0 != 0 }),
              !bytes.elementsEqual([2, 0, 0, 0, 0, 0]) else { return nil } // Redacted by macOS.
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}
