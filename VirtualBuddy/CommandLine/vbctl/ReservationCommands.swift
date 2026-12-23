import ArgumentParser
import Foundation

extension VBCtl {
    struct Reserve: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Reserve a stopped virtual machine for exclusive use.",
            discussion: """
            Choose the first available VM in the order given, or use --base to choose an existing linked VM.
            With --base and --create, always create a fresh disposable VM. Export the returned reservationID
            as VBCTL_RESERVATION and use vmUUID as the target until you run 'vbctl release'.
            """
        )

        @Argument(help: ArgumentHelp(MachineArgument.help, valueName: "vm"))
        var candidates: [String] = []
        @Option(help: "Select by base image name, UUID or bundle path.")
        var base: String?
        @Flag(help: "Create a new linked VM and move it to the Trash on release.")
        var create = false
        @Option(help: ArgumentHelp("Expire after this many idle seconds.", valueName: "seconds"))
        var ttl = 3600
        @OptionGroup var options: ControlOptions

        func validate() throws {
            guard candidates.isEmpty == (base != nil) else { throw ValidationError("Pass one or more VMs or a single --base.") }
            guard !create || base != nil else { throw ValidationError("--create requires --base.") }
            guard (1...Int(Int32.max)).contains(ttl) else { throw ValidationError("--ttl must be between 1 and 2147483647 seconds.") }
        }

        func run() async throws {
            try await options.run(.reserve(candidates: candidates.map { VMReference.normalized($0) },
                                           base: base.map { VMReference.normalized($0) }, create: create, ttl: ttl, requestID: UUID()))
        }
    }

    struct Renew: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Restart the reservation's idle timeout.")
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.renew) }
    }

    struct Release: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Release the reservation. By default, keep borrowed VMs and move disposable VMs to the Trash."
        )

        @Flag(help: "Keep the virtual machine even if it was created with --create.")
        var keep = false
        @Option(help: ArgumentHelp("Move this exact reserved VM to the Trash, even if borrowed.", valueName: "vm-uuid"))
        var trash: String?
        @OptionGroup var options: ControlOptions

        func validate() throws {
            guard let trash else { return }
            guard !keep else { throw ValidationError("Choose either --keep or --trash.") }
            guard UUID(uuidString: trash) != nil else { throw ValidationError("--trash requires the reserved VM's UUID.") }
        }

        func run() async throws { try await options.run(.release(keep: keep, trash: trash.flatMap(UUID.init(uuidString:)))) }
    }
}
