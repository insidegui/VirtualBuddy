import ArgumentParser
import Foundation

extension VMInput.Button: ExpressibleByArgument {}
extension VMKeyStroke.Modifier: ExpressibleByArgument {}

extension AutomationRequest.StartupWait: ExpressibleByArgument {}

struct ScreenWaitOptions: ParsableArguments {
    @Flag(help: "Return the final PNG instead of a fingerprint, or include it in --json.")
    var screenshot = false

    func validateOutput(_ options: ControlOptions) throws {
        do { _ = try ScreenWaitTimeout.validate(options.timeout) }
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

extension InputObservation.Condition: ExpressibleByArgument {}

struct InputOptions: ParsableArguments {
    @Option(help: "Capture before sending input, then wait for changed, stable, or stable_after_change.")
    var observe: InputObservation.Condition?

    @Option(help: "Include up to 8 timestamped frames with --observe and --json.")
    var frames: Int = InputObservation.frameRange.lowerBound

    @OptionGroup var screen: ScreenWaitOptions
    @OptionGroup var options: ControlOptions

    func validate() throws {
        guard observe != nil else {
            if screen.screenshot || frames != 0 { throw ValidationError("Use --observe with --screenshot or --frames.") }
            return
        }
        guard InputObservation.frameRange.contains(frames), frames == 0 || options.json else {
            throw ValidationError("Use --json and choose up to 8 frames.")
        }
        try screen.validateOutput(options)
    }

    func send(_ vm: String, _ action: VMInput) async throws {
        let feedback = observe.map { InputObservation(until: $0, timeout: options.timeout ?? Double(InputObservation.defaultTimeout), frames: frames) }
        try await options.run(.input(vm: vm, action: action, observe: feedback, screenshot: screen.screenshot))
    }
}

extension VBCtl {
    struct ObserveScreen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Return timestamped JPEG frames as JSON. Requires View access.",
            discussion: "Capture up to 12 frames. For example, use --duration 2 --fps 3 to get six frames."
        )
        @OptionGroup var machine: MachineArgument
        @Option(help: "Number of seconds to observe (1–5).") var duration = ScreenCaptureRequest.observationDefaults.duration
        @Option(help: "Frames per second (1–10).") var fps = ScreenCaptureRequest.observationDefaults.fps
        @Flag(help: "Read the last capture from the past five seconds without starting a new one.") var recent = false
        @OptionGroup var options: ControlOptions
        var request: ScreenCaptureRequest { .observe(duration: duration, fps: fps, recent: recent) }

        func validate() throws {
            guard request.isValid else { throw ValidationError("Choose 1–5 seconds at 1–10 fps, up to 12 frames.") }
            if options.timeout != nil { throw ValidationError("Use --duration to set the capture length.") }
        }

        func run() async throws { try await options.run(.capture(vm: machine.reference, request: request)) }
    }

    struct RecordScreen: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Record a silent MP4 to standard output or a file. Requires View access.",
            discussion: """
            Redirect standard output for a short clip or use --json for the movie and up to six timestamped JPEGs.
            Recordings include the guest pointer when available. Use --hide-cursor to omit it.
            With --output, record at the guest resolution up to 4K. The command waits for completion and --json returns only metadata.
            Press Control-C to finish early and save the file, or run record-screen <vm> --stop from another terminal.
            """
        )
        @OptionGroup var machine: MachineArgument
        @Option(name: .customLong("duration"), help: "Seconds to record (default 3, up to 10 or 1800 with --output).")
        var requestedDuration: Int?
        @Option(name: .customLong("fps"), help: "Frames per second (1–60, default 30 with --output, otherwise 1–10, default 10).")
        var requestedFPS: Int?
        @Option(name: .shortAndLong, help: "Save a new MP4 at this path (up to 1 GiB).")
        var output: String?
        @Flag(help: "Omit the guest mouse pointer from the recording.") var hideCursor = false
        @Flag(help: "Ask the active file recording to finish early.") var stop = false
        @OptionGroup var options: ControlOptions
        var duration: Int { requestedDuration ?? ScreenCaptureRequest.recordingDefaults.duration }
        var fps: Int { requestedFPS ?? (output == nil ? ScreenCaptureRequest.recordingDefaults.fps : ControlRecording.defaultFPS) }

        var command: ControlCommand {
            if stop { return .finishRecording(vm: machine.reference) }
            if output != nil { return .recordToFile(vm: machine.reference, duration: duration, fps: fps, showCursor: !hideCursor) }
            return .capture(vm: machine.reference, request: .record(duration: duration, fps: fps), showCursor: !hideCursor)
        }

        func validate() throws {
            if options.timeout != nil { throw ValidationError("Use --duration to set the recording length.") }
            if stop {
                guard output == nil, requestedDuration == nil, requestedFPS == nil, !hideCursor else {
                    throw ValidationError("Use --stop without --output, --duration, --fps or --hide-cursor.")
                }
                return
            }
            if let output {
                guard ControlRecording.frameRate.contains(fps) else {
                    throw ValidationError("Choose 1–\(ControlRecording.frameRate.upperBound) fps for a file recording.")
                }
                guard !output.isEmpty, output != "-", !output.hasSuffix("/") else {
                    throw ValidationError("Choose a filename for --output.")
                }
                guard ControlRecording.durationRange.contains(duration) else {
                    throw ValidationError("Choose 1–\(ControlRecording.durationRange.upperBound) seconds for a file recording.")
                }
                return
            }
            guard ScreenCaptureRequest.frameRate.contains(fps) else {
                throw ValidationError("Choose 1–10 fps or use --output for a higher frame rate.")
            }
            guard ScreenCaptureRequest.recordingDuration.contains(duration) else {
                throw ValidationError("Choose 1–10 seconds or use --output for a longer recording.")
            }
            guard options.json || isatty(STDOUT_FILENO) == 0 else {
                throw ValidationError("Redirect the recording to an MP4 file, use --output or use --json.")
            }
        }

        func run() async throws {
            try await options.run(command, recordingURL: output.map { URL(fileURLWithPath: $0) })
        }
    }
}

extension VBCtl.Input {
    struct Key: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Press a key or shortcut, such as command+shift+g, return, or left.")

        @OptionGroup var machine: MachineArgument
        @Argument(help: "A key optionally preceded by command+, shift+, option+, or control+.") var chord: String
        @OptionGroup var options: InputOptions

        func run() async throws { try await options.send(machine.reference, .key(chord)) }
    }

    struct TypeText: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "type", abstract: "Type ASCII text using the guest’s U.S. keyboard layout.")

        @OptionGroup var machine: MachineArgument
        @Argument(help: "Text to type. Omit to read standard input, including the final newline.") var text: String?
        @OptionGroup var options: InputOptions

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
            try await options.send(machine.reference, .type(value))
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
        @OptionGroup var options: InputOptions

        func run() async throws { try await options.send(machine.reference, .move(position.pixel)) }
    }

    struct Click: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Click at a screenshot pixel.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var position: Position
        @Option var button: VMInput.Button = .left
        @Option(name: .customLong("modifier"), help: "Hold a modifier during the click. Repeat to combine modifiers.")
        var modifiers: [VMKeyStroke.Modifier] = []
        @Option(help: "Number of clicks, from 1 to 3.") var count = 1
        @OptionGroup var options: InputOptions

        func run() async throws {
            let action = VMInput.click(position.pixel, button: button, count: count, modifiers: modifiers)
            try await options.send(machine.reference, action)
        }
    }

    struct Drag: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Drag between two screenshot pixels with the left button.")

        @OptionGroup var machine: MachineArgument
        @OptionGroup var position: Position
        @Argument var toX: Int
        @Argument var toY: Int
        @OptionGroup var options: InputOptions

        func run() async throws {
            try await options.send(machine.reference, .drag(from: position.pixel, to: .init(x: toX, y: toY)))
        }
    }

    struct Scroll: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Scroll at the current pointer position.")

        @OptionGroup var machine: MachineArgument
        @Option(parsing: .unconditional, help: "Horizontal wheel delta in pixels.") var dx: Int32 = 0
        @Option(parsing: .unconditional, help: "Vertical wheel delta in pixels.") var dy: Int32 = 0
        @OptionGroup var options: InputOptions

        func run() async throws {
            try await options.send(machine.reference, .scroll(dx: dx, dy: dy))
        }
    }
}
