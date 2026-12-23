import Foundation
import Testing
import Vision
@testable import VirtualBuddy

struct DialogRecognitionTests {
    typealias Button = PowerDialog.Button
    let now = ContinuousClock.now

    private func label(_ name: String, x: CGFloat = 0.5, y: CGFloat, confidence: Float = 1) -> ScreenText {
        ScreenText(name, confidence: confidence, bounds: CGRect(x: x - 0.02, y: y - 0.008, width: 0.04, height: 0.016))
    }

    private var desktop: [ScreenText] {
        [label("File", x: 0.08, y: 0.015), label("Edit", x: 0.14, y: 0.015)]
    }

    private var buttons: [ScreenText] {
        [label("Shut Down", y: 0.42), label("Restart", y: 0.47), label("Sleep", y: 0.52), label("Cancel", y: 0.57)]
    }

    private func sample(_ text: [ScreenText], at time: ContinuousClock.Instant) -> DialogObservation<Button> {
        DialogMatcher.evaluate(PowerDialog.definition, in: text, capturedAt: time)
    }

    @Test func powerDialogNeedsFourDistinctAlignedButtons() {
        #expect(PowerDialog.hasMenuBar(desktop))
        #expect(PowerDialog.hasMenuBar([label("Finder File Edit View", x: 0.12, y: 0.018)]))
        #expect(!PowerDialog.hasMenuBar([label("File Edit", y: 0.5)]))
        #expect(!PowerDialog.hasMenuBar(buttons))
        guard case .match = sample(buttons, at: now), case .absent = sample(desktop, at: now) else {
            Issue.record("Expected a unique power dialog and an unobstructed desktop." as Comment)
            return
        }
        let rest = Array(buttons.dropFirst())
        for text in [[], rest, buttons + buttons, rest + [label("Shut Down", y: 0.42, confidence: 0.2)],
                     rest + [label("Shut Down", x: 0.45, y: 0.42)], rest + [label("Shut Down", y: 0.62)],
                     rest + [label("Shut Down", y: 0.469)]] {
            guard case .inconclusive = sample(text, at: now) else {
                Issue.record("An unreadable, incomplete or ambiguous frame must not establish presence or absence." as Comment)
                continue
            }
        }
    }

    @Test func powerDialogUsesLanguageCorrectionAndRequiresExactLabels() {
        let request = ScreenTextRecognition.makeRequest(languages: ["en-US"])
        #expect(request.recognitionLanguages == ["en-US"])
        #expect(request.usesLanguageCorrection)

        // Vision's uncorrected top candidate at 800 × 904 had confidence 1.
        var misread = buttons
        misread[2] = label("Sieep", y: 0.52)
        guard case .inconclusive(.incomplete) = sample(misread, at: now) else {
            Issue.record("A misspelled button must not establish presence or absence." as Comment)
            return
        }
    }

    @Test func appearanceRequiresClearBaselineAndConsecutiveFreshCaptures() throws {
        #expect(DialogTracker(baseline: sample([], at: now), appearedAfter: now) == nil)
        #expect(DialogTracker(baseline: sample(buttons, at: now), appearedAfter: now) == nil)
        var tracker = try #require(DialogTracker(baseline: sample(desktop, at: now), appearedAfter: now))
        func update(_ ms: Int, _ text: [ScreenText]) -> DialogMatch<Button>? {
            let time = now + .milliseconds(ms)
            return tracker.update(sample(text, at: time), capturedAt: time)
        }
        #expect(update(-500, buttons) == nil)
        #expect(update(10, buttons) == nil)
        #expect(update(10, buttons) == nil)
        #expect(update(250, buttons) == nil)
        #expect(update(260, []) == nil)
        #expect(update(300, buttons) == nil)
        #expect(update(250, desktop) == nil)
        #expect(update(550, buttons)?.bounds[.shutDown]?.midY == 0.42)
    }

    @Test func aReadOnlySheetCanAlreadyBePresent() {
        enum Field { case cancel, save, title }
        let sheet = DialogDefinition<Field>(variants: [
            .init(elements: [
                .init(role: .save, labels: ["save", "save…"]),
                .init(role: .cancel, labels: ["cancel"]),
                .init(role: .title, labels: ["changes"], required: false)
            ], minimumConfidence: 0.9) { bounds in
                guard let cancel = bounds[.cancel], let save = bounds[.save] else { return false }
                return cancel.midY == save.midY && cancel.maxX < save.minX
            }
        ])
        let text = [label("Cancel", x: 0.45, y: 0.5), label("Save…", x: 0.55, y: 0.5)]
        var tracker = DialogTracker<Field>()
        func update(_ time: ContinuousClock.Instant) -> DialogMatch<Field>? {
            tracker.update(DialogMatcher.evaluate(sheet, in: text, capturedAt: time), capturedAt: time)
        }
        #expect(update(now) == nil)
        #expect(update(now + .seconds(1))?.bounds[.save]?.midX == 0.55)
    }

    @Test func cropAndVisionOriginAreAppliedOnce() {
        let rect = ScreenTextRecognition.displayBounds(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
                                                      crop: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.5))
        #expect(rect == CGRect(x: 0.375, y: 0.625, width: 0.25, height: 0.125))
        let regions = PowerDialog.regions(CGSize(width: 3840, height: 2160))
        #expect(regions == [CGRect(x: 0, y: 0, width: 1400, height: 220),
                            CGRect(x: 1120, y: 480, width: 1600, height: 1200)])
    }

    @MainActor @Test func existingPowerDialogCannotBecomeTheBaseline() async {
        let dialog = DialogSession(read: { desktop + buttons }, validate: {})
        await #expect(throws: ControlError.self) {
            try await PowerDialog.baseline(in: dialog, until: .now + .seconds(5))
        }
    }

    @MainActor @Test func anExpiredCaptureCannotAuthorizeInput() async throws {
        let dialog = DialogSession(read: {
            try await Task.sleep(for: .seconds(30))
            return desktop
        }, validate: {})
        do {
            _ = try await PowerDialog.baseline(in: dialog, until: .now + .milliseconds(30))
            Issue.record("An expired baseline was accepted" as Comment)
        } catch let error as ControlError {
            #expect(error.code == .timedOut)
        }
    }

    @MainActor @Test func confirmationRechecksTargetAndSendsAtMostOneClick() async throws {
        let definition = PowerDialog.definition
        guard case .match(let match) = sample(buttons, at: now) else {
            Issue.record("Missing initial match" as Comment)
            return
        }
        var inputs = [DialogSession.Input]()
        var authorized = true
        var frame = buttons
        let session = DialogSession(read: { frame }, validate: {
            if !authorized { throw ControlError(.accessDisabled, "Revoked") }
        }, input: { action, _ in inputs.append(action) })
        let end = now + .seconds(10)
        func confirm() async throws { try await session.confirm(.shutDown, in: definition, matching: match, until: end) }
        frame[0] = label("Shut Down", x: 0.52, y: 0.42)
        await #expect(throws: ControlError.self) { try await confirm() }
        frame = buttons
        authorized = false
        await #expect(throws: ControlError.self) { try await confirm() }
        authorized = true
        #expect(inputs.isEmpty)
        try await confirm()
        await #expect(throws: ControlError.self) { try await confirm() }
        await #expect(throws: ControlError.self) { try await session.send(.key("return"), until: end) }
        #expect(inputs == [.click(CGPoint(x: 0.5, y: 0.42), count: 1)])
    }

    @MainActor @Test func readOnlyAndExpiredObservationsCannotSendInput() async throws {
        let readOnly = DialogSession(read: { [] }, validate: {})
        await #expect(throws: ControlError.self) { try await readOnly.send(.key("return"), until: .now + .seconds(1)) }
        let expired = DialogSession(read: { [] }, validate: {}, input: { _, _ in
            Issue.record("Delivered expired input" as Comment)
        })
        await #expect(throws: ControlError.self) { try await expired.send(.key("return"), until: .now) }
    }

    @Test func clicksUseNormalizedDisplayCoordinates() throws {
        let size = CGSize(width: 1440, height: 900)
        let click = DialogSession.Input.click(CGPoint(x: 0.75, y: 0.25), count: 2)
        guard case .click(let point, .left, 2, []) = try click.action(on: size) else {
            Issue.record("Expected a double-click" as Comment)
            return
        }
        #expect(point.x == 1080 && point.y == 225)
        for x in [CGFloat.nan, .infinity, -0.001, 1] {
            #expect(throws: ControlError.self) {
                try DialogSession.Input.click(CGPoint(x: x, y: 0.5), count: 1).action(on: size)
            }
        }
    }
}
