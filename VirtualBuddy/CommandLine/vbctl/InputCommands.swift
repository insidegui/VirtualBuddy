import ArgumentParser
import Foundation

extension VMInput.Button: ExpressibleByArgument {}
extension VMKeyStroke.Modifier: ExpressibleByArgument {}

extension AutomationRequest.StartupWait: ExpressibleByArgument {}

struct ScreenWaitOptions: ParsableArguments {
    @Flag(help: "Return the final PNG instead of a fingerprint, or include it in --json.")
    var screenshot = false

    func validateOutput(_ options: ControlOptions) throws {
        do { _ = try ControlProtocol.screenTimeout(options.timeout) }
        catch { throw ValidationError(error.localizedDescription) }
        if screenshot { try options.requireImageOutput() }
    }
}

private extension ControlOptions {
    func requireImageOutput() throws {
        guard json || isatty(STDOUT_FILENO) == 0 else {
            throw ValidationError("Redirect the screenshot to a PNG file or use --json.")
        }
    }
}

extension VBCtl {
    struct WaitForScreen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Wait for a virtual machine’s screen to become interactive, change, or settle.",
            discussion: """
            Requires View access. Prints a fingerprint for use with --since. By default, waits up to 60 seconds \
            for an interactive screen. Use --timeout to wait up to 90 seconds. Exits with code 7 on timeout.
            """
        )

        enum Condition: String, CaseIterable, ExpressibleByArgument {
            case interactive, changed, stable
        }

        @OptionGroup var machine: MachineArgument
        @Option(help: "Use changed to compare with the first frame of the wait or with --since.")
        var condition: Condition?

        @Option(help: ArgumentHelp("Compare with a fingerprint from vbctl screenshot or an earlier wait. Implies --condition changed.",
                               valueName: "fingerprint"),
                transform: { value in
                    guard let id = UUID(uuidString: value) else { throw ValidationError("Use a fingerprint from vbctl.") }
                    return id
                })
        var since: UUID?

        @OptionGroup var screen: ScreenWaitOptions
        @OptionGroup var options: ControlOptions

        func validate() throws {
            if since != nil, let condition, condition != .changed {
                throw ValidationError("Use --since only with --condition changed.")
            }
            try screen.validateOutput(options)
        }

        var command: ControlCommand {
            let target: AutomationRequest.ScreenCondition
            switch condition ?? (since == nil ? .interactive : .changed) {
            case .interactive: target = .interactive
            case .changed: target = .changed(since: since)
            case .stable: target = .stable
            }
            return .waitForScreen(vm: machine.reference, condition: target, screenshot: screen.screenshot)
        }

        func run() async throws { try await options.run(command) }
    }

    struct Screenshot: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a PNG screenshot of the running virtual machine to standard output.",
            discussion: "Redirect output to a file or use --json to get a base64-encoded PNG."
        )

        @OptionGroup var machine: MachineArgument
        @OptionGroup var options: ControlOptions

        @Flag(help: "Return a fingerprint for wait-for-screen --since without the PNG.")
        var fingerprint = false

        func run() async throws {
            if !fingerprint { try options.requireImageOutput() }
            try await options.run(.screenshot(vm: machine.reference, fingerprintOnly: fingerprint))
        }
    }

    struct Input: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Send keyboard and pointer input to a running virtual machine.",
            discussion: "Coordinates are pixels in a vbctl screenshot, measured from the top left.",
            subcommands: [Key.self, TypeText.self, Move.self, Click.self, Drag.self, Scroll.self]
        )
    }
}

extension VBCtl.Input {
    struct Key: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Press a key or shortcut, such as command+shift+g, return, or left.")

        @OptionGroup var machine: MachineArgument
        @Argument(help: "A key optionally preceded by command+, shift+, option+, or control+.") var chord: String
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.input(vm: machine.reference, action: .key(chord))) }
    }

    struct TypeText: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "type", abstract: "Type ASCII text using the guest’s U.S. keyboard layout.")

        @OptionGroup var machine: MachineArgument
        @Argument(help: "Text to type. Omit to read standard input, including the final newline.") var text: String?
        @OptionGroup var options: ControlOptions

        func run() async throws {
            let value: String
            if let text {
                value = text
            } else {
                guard isatty(STDIN_FILENO) == 0 else { throw ValidationError("Supply text or pipe it into vbctl.") }
                var data = Data()
                let limit = VMKeyStroke.maximumTextBytes
                while data.count <= limit,
                      let chunk = try FileHandle.standardInput.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
                    data.append(chunk)
                }
                value = String(decoding: data, as: UTF8.self)
            }
            try await options.run(.input(vm: machine.reference, action: .type(value)))
        }
    }

    struct Position: ParsableArguments {
        @Argument var x: Int
        @Argument var y: Int

        var pixel: VMInput.Pixel { .init(x: x, y: y) }
    }

    struct Move: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Move the pointer to a screenshot pixel.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var position: Position
        @OptionGroup var options: ControlOptions

        func run() async throws { try await options.run(.input(vm: machine.reference, action: .move(position.pixel))) }
    }

    struct Click: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Click at a screenshot pixel.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var position: Position
        @Option var button: VMInput.Button = .left
        @Option(name: .customLong("modifier"), help: "Hold a modifier during the click. Repeat to combine modifiers.")
        var modifiers: [VMKeyStroke.Modifier] = []
        @Option(help: "Number of clicks, from 1 to 3.") var count = 1
        @OptionGroup var options: ControlOptions

        func run() async throws {
            let action = VMInput.click(position.pixel, button: button, count: count, modifiers: modifiers)
            try await options.run(.input(vm: machine.reference, action: action))
        }
    }

    struct Drag: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Drag between two screenshot pixels with the left button.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var position: Position
        @Argument var toX: Int
        @Argument var toY: Int
        @OptionGroup var options: ControlOptions

        func run() async throws {
            try await options.run(.input(vm: machine.reference, action: .drag(from: position.pixel, to: .init(x: toX, y: toY))))
        }
    }

    struct Scroll: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Scroll at the current pointer position.")

        @OptionGroup var machine: MachineArgument
        @Option(parsing: .unconditional, help: "Horizontal wheel delta in pixels.") var dx: Int32 = 0
        @Option(parsing: .unconditional, help: "Vertical wheel delta in pixels.") var dy: Int32 = 0
        @OptionGroup var options: ControlOptions

        func run() async throws {
            try await options.run(.input(vm: machine.reference, action: .scroll(dx: dx, dy: dy)))
        }
    }
}
