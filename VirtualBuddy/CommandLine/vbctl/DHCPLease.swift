import Darwin
import Foundation

/// A condition that can change while the guest boots. Permission and configuration errors are terminal.
struct NetworkPending: Error, Sendable {
    let reason: ControlError

    init(_ message: String, code: ControlError.Code = .notFound) {
        reason = ControlError(code, message)
    }
}

struct DHCPLease: Sendable, Equatable {
    let address: String
    let expiresAt: Date

    /// bootpd omits leading zeros in individual octets.
    static func canonicalMAC(_ string: String) -> String? {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ (1...2).contains($0.utf8.count) && $0.allSatisfy(\.isHexDigit) }) else {
            return nil
        }
        return parts.map { ($0.count == 1 ? "0" : "") + $0.uppercased() }.joined(separator: ":")
    }

    static func lookup(mac: String) throws -> DHCPLease {
        let path = "/var/db/dhcpd_leases"
        let limit = 4 * 1024 * 1024
        let data: Data
        do {
            // Reopen on every attempt. bootpd can replace the file during a renewal.
            let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? file.close() }
            data = try file.read(upToCount: limit + 1) ?? Data()
        } catch CocoaError.fileReadNoSuchFile {
            throw NetworkPending("The host hasn't created its DHCP lease file yet.")
        } catch {
            throw ControlError(.failure, "Can't read \(path). \(error.localizedDescription)")
        }
        guard data.count <= limit else {
            throw ControlError(.failure, "The host's DHCP lease file exceeds \(limit) bytes.")
        }
        return try resolve(mac: mac, in: String(decoding: data, as: UTF8.self), now: Date())
    }

    static func resolve(mac: String, in contents: String, now: Date) throws -> DHCPLease {
        let malformed = NetworkPending("The host's DHCP lease file is incomplete or malformed.")
        var reading = false
        var fields = [String: String]()
        var match: DHCPLease?
        var otherAddresses = Set<String>()

        for line in contents.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            if text == "{" {
                guard !reading else { throw malformed }
                reading = true
                fields.removeAll(keepingCapacity: true)
                continue
            }
            guard reading else { throw malformed }
            if text != "}" {
                guard let separator = text.firstIndex(of: "=") else { throw malformed }
                let key = String(text[..<separator])
                if key == "lease" || key == "hw_address" || key == "ip_address" {
                    let value = String(text[text.index(after: separator)...])
                    guard fields.updateValue(value, forKey: key) == nil else { throw malformed }
                }
                continue
            }

            reading = false
            guard let expiry = fields["lease"], expiry.hasPrefix("0x"),
                  let seconds = UInt32(expiry.dropFirst(2), radix: 16) else { throw malformed }
            let expiresAt = Date(timeIntervalSince1970: TimeInterval(seconds))
            guard expiresAt > now else { continue }

            guard let address = fields["ip_address"], ipv4(address) != nil else { throw malformed }
            // A DUID, an unbound lease or a non-Ethernet record can still conflict with our IP.
            guard let hardware = fields["hw_address"], hardware.hasPrefix("1,"),
                  canonicalMAC(String(hardware.dropFirst(2))) == mac else {
                otherAddresses.insert(address)
                continue
            }
            if let match, match.address != address {
                throw NetworkPending("Multiple unexpired DHCP addresses match this MAC.", code: .ambiguous)
            }
            match = DHCPLease(address: address, expiresAt: max(match?.expiresAt ?? expiresAt, expiresAt))
        }
        guard !reading else { throw malformed }
        guard let match else {
            throw NetworkPending("No current DHCP lease matches the adapter. Check that the guest uses IPv4 DHCP with its MAC address.")
        }
        guard !otherAddresses.contains(match.address) else {
            throw NetworkPending("The DHCP address is also leased to another client.", code: .ambiguous)
        }
        return match
    }

    /// Return a host-order IPv4 number. Only a numeric unicast address may reach the probe.
    static func ipv4(_ string: String) -> UInt32? {
        var value = in_addr()
        guard !string.utf8.contains(0), inet_pton(AF_INET, string, &value) == 1 else { return nil }
        let ip = UInt32(bigEndian: value.s_addr)
        guard (1...223).contains(ip >> 24), ip >> 24 != 127, ip >> 16 != 0xa9fe else { return nil }
        return ip
    }
}
