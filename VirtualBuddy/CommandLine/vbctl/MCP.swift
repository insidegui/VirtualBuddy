import ArgumentParser
import Foundation

extension VBCtl {
    struct MCP: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "mcp",
            abstract: "Run the local Model Context Protocol server over standard input and output.",
            discussion: "Requires macOS 15 or later and MCP access in Security settings. Only approved virtual machines are visible."
        )

        @Option(help: "Limit this server to one approved virtual machine by UUID.")
        var vm: String?

        @Flag(help: "Fail tool calls if VirtualBuddy isn't running.")
        var noLaunch = false

        static func verifyHelper(at executable: URL) throws {
            try AutomationEndpoint(role: .host).peer.validateExecutable(at: executable)
        }

        func run() throws {
            guard #available(macOS 15, *) else { throw ValidationError("MCP requires macOS 15 or later.") }
            let executable = ControlClient.applicationURL.appendingPathComponent("Contents/Helpers/VirtualBuddyMCP")
            var arguments = [executable.path]
            if let vm {
                guard let id = UUID(uuidString: vm) else { throw ValidationError("--vm requires a UUID.") }
                arguments += ["--vm", id.uuidString]
            }
            if noLaunch { arguments.append("--no-launch") }

            // Replace the launcher so the client owns the server's lifetime and stdio directly.
            do {
                try Self.verifyHelper(at: executable)
            } catch {
                throw ValidationError("Couldn't verify the bundled VirtualBuddy MCP server.")
            }
            let argv = arguments.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            guard argv.dropLast().allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
            execv(executable.path, argv)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
