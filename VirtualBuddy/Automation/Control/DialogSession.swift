import Foundation

/// One reservation on a live display. The frame source, access checks and
/// optional input sink are supplied by VMInteractionService for this operation.
@MainActor
final class DialogSession {
    typealias Instant = ContinuousClock.Instant
    enum Input: Equatable {
        case key(String)
        /// Coordinates are fractions of the guest display, measured from the top left.
        case click(CGPoint, count: Int)

        func action(on size: CGSize) throws -> VMInput {
            switch self {
            case .key(let chord):
                return .key(chord)
            case .click(let point, let count):
                guard (0..<1).contains(point.x), (0..<1).contains(point.y), VMInput.clickCount.contains(count) else {
                    throw ControlError(.invalidState, "Couldn’t verify the click target on the guest display.")
                }
                let pixel = VMInput.Pixel(x: Int(point.x * size.width), y: Int(point.y * size.height))
                return .click(pixel, button: .left, count: count, modifiers: [])
            }
        }
    }

    private let readFrame: () async throws -> [ScreenText]
    private let validate: () throws -> Void
    private let input: ((Input, Instant) async throws -> Void)?
    private var sending = false
    private var confirmed = false

    init(read: @escaping () async throws -> [ScreenText],
         validate: @escaping () throws -> Void,
         input: ((Input, Instant) async throws -> Void)? = nil) {
        self.readFrame = read
        self.validate = validate
        self.input = input
    }

    func send(_ action: Input, until deadline: Instant) async throws {
        try check(until: deadline)
        guard let input, !sending, !confirmed else {
            throw ControlError(.invalidState, "This observation cannot send input.")
        }
        sending = true
        defer { sending = false }
        try await input(action, deadline)
    }

    func check(until deadline: Instant) throws {
        try Task.checkCancellation()
        try validate()
        guard Instant.now < deadline else {
            throw ControlError(.timedOut, "Timed out checking the guest display.")
        }
    }

    /// Vision can spend a long time loading its models and may not return
    /// immediately on cancellation. Only the reader can outlive the deadline.
    /// It has no path to input or lifecycle actions.
    private func read(until deadline: Instant) async throws -> [ScreenText] {
        let (samples, result) = AsyncThrowingStream.makeStream(of: [ScreenText].self)
        let reader = Task { [readFrame] in
            do {
                try Task.checkCancellation()
                let text = try await readFrame()
                try Task.checkCancellation()
                result.yield(text)
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            result.finish(throwing: ControlError(.timedOut, "Timed out reading the guest display."))
        }
        defer {
            reader.cancel()
            timer.cancel()
        }
        var iterator = samples.makeAsyncIterator()
        guard let text = try await iterator.next() else { throw CancellationError() }
        return text
    }

    /// Evaluate all conditions for this capture together. Never publish the
    /// private frame or its text as a screenshot or a recording preview.
    func inspect<T>(until deadline: Instant, _ evaluate: ([ScreenText], Instant) throws -> T) async throws -> T {
        try check(until: deadline)
        let capturedAt = Instant.now
        let text = try await read(until: deadline)
        try check(until: deadline)
        return try evaluate(text, capturedAt)
    }

    func wait<Role>(for definition: DialogDefinition<Role>, tracking initial: DialogTracker<Role> = .init(),
                    until deadline: Instant) async throws -> DialogMatch<Role> {
        var tracker = initial
        while true {
            let match = try await inspect(until: deadline) { text, time in
                let sample = DialogMatcher.evaluate(definition, in: text, capturedAt: time)
                if case .inconclusive(.ambiguous) = sample {
                    throw ControlError(.invalidState, "The guest dialog is ambiguous. No click was sent.")
                }
                return tracker.update(sample, capturedAt: time)
            }
            if let match { return match }
            try await Task.sleep(until: min(.now + .milliseconds(250), deadline), clock: .continuous)
        }
    }

    func confirm<Role>(_ role: Role, in definition: DialogDefinition<Role>, matching previous: DialogMatch<Role>,
                       until deadline: Instant) async throws {
        guard let input, !sending, !confirmed else {
            throw ControlError(.invalidState, "This observation cannot send input.")
        }
        let point = try await inspect(until: deadline) { text, time in
            guard time > previous.capturedAt, Instant.now - time < .seconds(1),
                  case .match(let fresh) = DialogMatcher.evaluate(definition, in: text, capturedAt: time),
                  previous.agrees(with: fresh), let target = fresh.bounds[role] else {
                throw ControlError(.invalidState, "The guest dialog changed or could not be verified. No click was sent.")
            }
            return CGPoint(x: target.midX, y: target.midY)
        }
        try check(until: deadline)
        guard !sending, !confirmed else { throw ControlError(.invalidState, "A click was already sent.") }
        confirmed = true
        try await input(.click(point, count: 1), deadline)
    }
}
