import ArgumentParser
import Foundation

extension VBCtl {
    struct NetworkIP: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "ip",
            abstract: "Print a running NAT guest's DHCP IPv4 address without contacting the guest."
        )

        @OptionGroup var target: NetworkTarget
        @Flag(help: "Wait for a lease for up to 60 seconds, or the time given by --timeout.")
        var wait = false

        func run() async throws { try await target.resolve(wait: wait, port: nil) }
    }

    struct NetworkWaitForSSH: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "wait-for-ssh",
            abstract: "Wait for a NAT guest to send an SSH-2 identification and print its IPv4 address.",
            discussion: "Waits up to 60 seconds by default, including DHCP discovery. Does not authenticate or check host keys."
        )

        @OptionGroup var target: NetworkTarget
        @Option(help: "The guest's SSH port.")
        var port: UInt16 = 22

        func validate() throws {
            guard port > 0 else { throw ValidationError("Use a port between 1 and 65535.") }
        }

        func run() async throws { try await target.resolve(wait: true, port: port) }
    }

    struct NetworkTarget: ParsableArguments {
        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions
        @Option(help: "Select a NAT adapter by MAC address when more than one is attached.")
        var mac: String?

        mutating func validate() throws {
            if let mac {
                guard let address = DHCPLease.canonicalMAC(mac) else {
                    throw ValidationError("Use a MAC address with six colon-separated hexadecimal octets.")
                }
                self.mac = address
            }
        }

        func resolve(wait: Bool, port: UInt16?) async throws {
            do {
                let snapshot = GuestNetworkDiscovery.liveSnapshot(reservationID: try options.reservationID())
                let result = try await GuestNetworkDiscovery(snapshot: snapshot).resolve(
                    vm: machine.reference, mac: mac, launch: !options.noLaunch, wait: wait,
                    port: port, timeout: options.timeout ?? 60
                )
                print(options.json ? try ControlOutput.json(result) : result.address)
            } catch let error as ControlError {
                ControlOptions.printError(options.json ? ControlOutput.json(error) : "vbctl: \(error.message)")
                throw ExitCode(error.exitCode)
            }
        }
    }
}
