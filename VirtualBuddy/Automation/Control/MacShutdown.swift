import Foundation
import VirtualCore

enum PowerDialog {
    enum Button: Sendable, CaseIterable { case shutDown, restart, sleep, cancel }

    static let definition = DialogDefinition<Button>(variants: [
        .init(elements: [
            .init(role: .shutDown, labels: ["shut down"]),
            .init(role: .restart, labels: ["restart"]),
            .init(role: .sleep, labels: ["sleep"]),
            .init(role: .cancel, labels: ["cancel"])
        ], minimumConfidence: 0.8) { bounds in
            let buttons = Button.allCases.compactMap { bounds[$0] }
            guard buttons.count == Button.allCases.count,
                  buttons.allSatisfy({ abs($0.midX - 0.5) < 0.04 && (0.2...0.8).contains($0.midY) }) else { return false }
            let gaps = zip(buttons, buttons.dropFirst()).map { $1.midY - $0.midY }
            guard let smallest = gaps.min(), let largest = gaps.max() else { return false }
            return smallest >= 0.012 && largest <= 0.10 && largest < smallest * 1.6
                && buttons.allSatisfy { $0.height < smallest }
        }
    ])

    /// On large displays Vision can lose small text when analyzing the whole
    /// image. Inspect the menu bar and the center at the original capture scale.
    static func regions(_ size: CGSize) -> [CGRect] {
        let full = CGRect(origin: .zero, size: size)
        guard size.height >= 1600 else { return [full] }
        let center = CGRect(x: full.midX - 800, y: full.midY - 600, width: 1600, height: 1200).intersection(full)
        let menu = CGRect(x: 0, y: 0, width: min(size.width, 1400), height: min(220, center.minY.rounded(.down)))
        return [menu, center]
    }

    /// Positive evidence for an English desktop. A blank, locked or booting
    /// display must never count as an absence of the power dialog.
    static func hasMenuBar(_ text: [ScreenText]) -> Bool {
        let menu = text.filter { $0.confidence >= 0.8 && $0.bounds.midY < 0.06 && $0.bounds.midX < 0.6 }
        // Vision may combine several adjacent menu titles into one observation.
        let titles = menu.sorted { $0.bounds.minX < $1.bounds.minX }.flatMap { item in
            item.label.split(whereSeparator: \.isWhitespace).map { ($0, item.bounds.midY) }
        }
        return zip(titles, titles.dropFirst()).contains { file, edit in
            file.0 == "file" && edit.0 == "edit" && abs(file.1 - edit.1) < 0.005
        }
    }

    @MainActor
    static func baseline(in dialog: DialogSession, until deadline: ContinuousClock.Instant) async throws
        -> (sample: DialogObservation<Button>, time: ContinuousClock.Instant) {
        // The cold pass may describe a desktop from many seconds ago. Repeat
        // once with a warm recognizer before making any change to the guest.
        for _ in 0..<2 {
            let (sample, time) = try await dialog.inspect(until: deadline) { text, time in
                guard hasMenuBar(text) else {
                    throw ControlError(.invalidState, "Show the unlocked English macOS desktop with its menu bar and try again. No shutdown was requested.")
                }
                return (DialogMatcher.evaluate(definition, in: text, capturedAt: time), time)
            }
            guard case .absent = sample else {
                throw ControlError(.invalidState, "Dismiss any open guest dialog and try again. No shutdown was requested.")
            }
            if ContinuousClock.now - time < .seconds(1) { return (sample, time) }
        }
        throw ControlError(.invalidState, "Couldn’t get a fresh guest desktop image. No shutdown was requested.")
    }
}

@available(macOS 14.4, *)
extension VMInteractionService {
    func confirmShutdown(in context: VMOperationContext, target: VMAutomationService.ShutdownTarget, timeout: Double) async throws {
        let controller = target.controller
        let run = target.run
        let deadline = ContinuousClock.now + .seconds(timeout)
        var requested = false
        var clicked = false

        func expiry() -> ControlError {
            let message: String
            if clicked {
                message = "Clicked Shut Down, but the guest hasn’t stopped. Check for unsaved documents."
            } else if requested {
                message = "Couldn’t verify the new macOS power dialog in time. No click was sent."
            } else {
                message = "Timed out checking the guest desktop. No shutdown was requested."
            }
            return ControlError(.timedOut, message)
        }

        func validateRun() throws {
            try Task.checkCancellation()
            guard controller.currentRun === run, case .active = run.phase else {
                throw ControlError(.invalidState, "The virtual machine changed during shutdown.")
            }
            guard ContinuousClock.now < deadline else { throw expiry() }
        }

        let allowMinimized: Bool
        if #available(macOS 27, *) { allowMinimized = true } else { allowMinimized = false }
        do {
            try await withDialogSession(in: context, languages: ["en-US"], control: true,
                                        regions: PowerDialog.regions, allowMinimized: allowMinimized) {
                try validateRun()
                if controller.state.isPaused { try await controller.resume() }
                try validateRun()
            } perform: { dialog in
                let definition = PowerDialog.definition
                let baseline = try await PowerDialog.baseline(in: dialog, until: deadline)
                try await controller.stop {
                    try validateRun()
                    try dialog.check(until: deadline)
                    guard ContinuousClock.now - baseline.time < .seconds(1) else {
                        throw ControlError(.invalidState, "The guest desktop check expired. No shutdown was requested.")
                    }
                    guard deadline - ContinuousClock.now >= .seconds(1) else { throw expiry() }
                    self.record(.shutdown, from: context.source, for: context.vm)
                }
                requested = true
                let request = ContinuousClock.now
                guard let tracker = DialogTracker(baseline: baseline.sample, appearedAfter: request) else {
                    throw ControlError(.invalidState, "The power dialog was already open.")
                }
                // Don't click an unrelated prompt that appears late in a long wait.
                let cutoff = min(deadline, request + .seconds(10))
                let match = try await dialog.wait(for: definition, tracking: tracker, until: cutoff)
                try validateRun()
                try await dialog.confirm(.shutDown, in: definition, matching: match, until: cutoff)
                clicked = true
            }
        } catch {
            try Task.checkCancellation()
            // A guest may shut down without a dialog, removing its display mid-capture.
            if !requested || !run.isFinishingGuestShutdown {
                if (error as? ControlError)?.code == .timedOut { throw expiry() }
                throw error
            }
        }

        while try !target.didShutDown() {
            guard ContinuousClock.now < deadline else { throw expiry() }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(200)), clock: .continuous)
        }
    }
}

private extension VMRun {
    var isFinishingGuestShutdown: Bool {
        switch phase {
        case .cleaningUp, .guestStopped: true
        default: false
        }
    }
}
