import CoreGraphics
import Foundation
import Testing
@testable import VirtualBuddy

struct ScreenObservationTests {
    private func screen(_ draw: (CGContext) -> Void = { _ in }) throws -> ScreenObservation {
        let context = try #require(CGContext(data: nil, width: 320, height: 192, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 192))
        context.setFillColor(gray: 1, alpha: 1)
        draw(context)
        return try ScreenObservation(#require(context.makeImage()))
    }

    private func desktop(caret: Bool = false) throws -> ScreenObservation {
        try screen { context in
            context.fill(CGRect(x: 0, y: 184, width: 320, height: 8))
            if caret { context.fill(CGRect(x: 90, y: 80, width: 1, height: 7)) }
        }
    }

    @Test func startupFramesDoNotBecomeInteractiveJustBecauseTheyStopChanging() throws {
        let black = try screen()
        let startup = try screen { context in
            context.fillEllipse(in: CGRect(x: 150, y: 93, width: 20, height: 22))
            context.fill(CGRect(x: 130, y: 67, width: 60, height: 2))
        }
        let now = ContinuousClock.now
        var wait = ScreenWaitTracker(.interactive)
        let blackReady = wait.matches(black, connected: false, now: now)
        #expect(!blackReady)
        let progressReady = wait.matches(startup, connected: false, now: now + .seconds(2))
        #expect(!progressReady)
        let earlyConnection = wait.matches(startup, connected: true, now: now + .seconds(10))
        #expect(!earlyConnection)
        let ready = try desktop()
        let guestReady = wait.matches(ready, connected: true, now: now + .seconds(11))
        #expect(guestReady)
    }

    @Test func fallbackRequiresSustainedContentAndResetsOnBlack() throws {
        var wait = ScreenWaitTracker(.interactive)
        let now = ContinuousClock.now
        let ready = try desktop()
        let blank = try screen()
        let firstFrame = wait.matches(ready, connected: false, now: now)
        #expect(!firstFrame)
        let interrupted = wait.matches(blank, connected: false, now: now + .milliseconds(500))
        #expect(!interrupted)
        let secondFrame = wait.matches(ready, connected: false, now: now + .seconds(2))
        #expect(!secondFrame)
        let confirmed = wait.matches(ready, connected: false, now: now + .seconds(3))
        #expect(confirmed)
        var display = ScreenWaitTracker(.display)
        let displayReady = display.matches(blank, connected: false)
        #expect(displayReady)
    }

    @Test func changesIgnoreCaretButRestartTheQuietIntervalForAWindow() throws {
        let original = try desktop()
        let blink = try desktop(caret: true)
        let window = try screen { $0.fill(CGRect(x: 12, y: 40, width: 140, height: 80)) }
        let now = ContinuousClock.now
        var change = ScreenWaitTracker(.changed(original))
        let blinkChanged = change.matches(blink, connected: true)
        #expect(!blinkChanged)
        let windowChanged = change.matches(window, connected: true)
        #expect(windowChanged)
        var stable = ScreenWaitTracker(.stable)
        let firstSample = stable.matches(original, connected: true, now: now)
        #expect(!firstSample)
        let afterChange = stable.matches(window, connected: true, now: now + .milliseconds(700))
        #expect(!afterChange)
        let tooSoon = stable.matches(window, connected: true, now: now + .seconds(1))
        #expect(!tooSoon)
        let settled = stable.matches(window, connected: true, now: now + .seconds(2))
        #expect(settled)
    }

    @Test func changeWithoutTokenUsesFirstFrameAsReference() throws {
        let original = try desktop()
        let changed = try screen { $0.fill(CGRect(x: 0, y: 0, width: 90, height: 120)) }
        var tracker = ScreenWaitTracker(.changed(nil))
        let first = tracker.matches(original, connected: false)
        let same = tracker.matches(original, connected: false)
        tracker.reset()
        let different = tracker.matches(changed, connected: false)
        #expect(!first)
        #expect(!same)
        #expect(different)
    }

    @Test func fingerprintsAreOpaqueBoundedAndScopedToOneDisplay() throws {
        let frame = try desktop()
        var history = ScreenHistory()
        let now = ContinuousClock.now
        let token = history.insert(frame, now: now)
        #expect(history.lookup(token, now: now) != nil)
        #expect(ScreenHistory().lookup(token) == nil)
        #expect(history.lookup(token, now: now + .seconds(300)) == nil)
        for _ in 0..<8 {
            let next = history.insert(frame)
            #expect(next != token)
        }
        #expect(history.lookup(token) == nil)
    }
}
