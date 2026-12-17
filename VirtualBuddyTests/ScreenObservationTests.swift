import AVFoundation
import CoreGraphics
import CoreImage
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

    @Test func feedbackWaitsForChangeBeforeCountingQuietTime() throws {
        let original = try desktop()
        let window = try screen { $0.fill(CGRect(x: 12, y: 40, width: 140, height: 80)) }
        let start = ContinuousClock.now
        var tracker = InputFeedbackTracker(baseline: original)
        let early = tracker.matches(.stableAfterChange, sample: original, now: start)
        let still = tracker.matches(.stableAfterChange, sample: original, now: start + .seconds(2))
        #expect(!early && !still)
        tracker.update(window)
        let changed = tracker.matches(.changed, sample: window, now: start + .seconds(3))
        #expect(changed)
        let moving = tracker.matches(.stableAfterChange, sample: window, now: start + .seconds(3))
        let settled = tracker.matches(.stableAfterChange, sample: window, now: start + .seconds(4))
        #expect(!moving && settled)
        // Transitions that finish during a long input operation are still seen.
        var fast = InputFeedbackTracker(baseline: original)
        fast.update(window)
        let transient = fast.matches(.changed, sample: original)
        #expect(transient)
    }

    @Test func recordingShowsAChangeThatDisappearsBeforeTheEnd() throws {
        let background = StreamFrame(time: .now, observation: try desktop(), jpeg: Data([1]))
        let card = StreamFrame(time: .now, observation: try screen {
            $0.fill(CGRect(x: 75, y: 55, width: 170, height: 80))
        }, jpeg: Data([2]))
        var frames = Array(repeating: background, count: 48)
        for index in 10..<28 { frames[index] = card }

        let previews = ScreenRecording.representativeFrames(frames, fps: 6, byteBudget: 100)
        #expect(previews.map { $0.jpeg?.first } == [1, 2, 1])
        #expect(previews.map { $0.timestamp } == [0, 19.0 / 6, 47.0 / 6])
        #expect(previews.map { $0.changed } == [nil, true, true])
    }

    @Test func recordingIgnoresCaretAndKeepsTheLastFrame() throws {
        let first = StreamFrame(time: .now, observation: try desktop(), jpeg: Data([1]))
        let blink = StreamFrame(time: .now, observation: try desktop(caret: true), jpeg: Data([2]))
        let previews = ScreenRecording.representativeFrames([first, blink, first, blink], fps: 2, byteBudget: 100)
        #expect(previews.count == 1)
        #expect(previews.first?.timestamp == 1.5)
        #expect(previews.first?.jpeg == blink.jpeg)
    }

    @Test func busyRecordingPrioritizesDistinctLastingViewsWithinBothLimits() throws {
        var frames = [StreamFrame]()
        for index in 1...10 {
            let observation = try screen { $0.fill(CGRect(x: index * 24, y: 25, width: 16, height: 40)) }
            frames.append(StreamFrame(time: .now, observation: observation, jpeg: Data([UInt8(index)])))
        }
        let card = StreamFrame(time: .now, observation: try screen {
            $0.fill(CGRect(x: 50, y: 20, width: 190, height: 140))
        }, jpeg: Data([99]))
        frames.insert(contentsOf: Array(repeating: card, count: 5), at: 3)
        let previews = ScreenRecording.representativeFrames(frames, fps: 5, byteBudget: 100)
        #expect(previews.count == 6)
        #expect(previews.map { $0.timestamp } == previews.map { $0.timestamp }.sorted())
        #expect(previews.first?.timestamp == 0)
        #expect(previews.last?.timestamp == 14.0 / 5)
        let limited = ScreenRecording.representativeFrames(frames, fps: 5, byteBudget: 3)
        #expect(limited.map { $0.jpeg?.first } == [1, 99, 10])
        let last = ScreenRecording.representativeFrames(frames, fps: 5, byteBudget: 1)
        #expect(last.map { $0.jpeg?.first } == [10])
        #expect(ScreenRecording.representativeFrames(frames, fps: 5, byteBudget: 0).isEmpty)
    }

    @Test(arguments: [1, 3, 10])
    func recordingPreservesDurationEvenWithASingleFrame(fps: Int) async throws {
        let size = CGSize(width: 320, height: 192)
        let image = CIImage(color: .blue).cropped(to: CGRect(origin: .zero, size: size))
        let jpeg = try #require(CIContext().jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB()))
        let pixels = try #require(CIContext().createCGImage(image, from: image.extent))
        let frame = StreamFrame(time: .now, observation: try ScreenObservation(pixels), jpeg: jpeg)
        let result = try await ScreenRecording.encode(Array(repeating: frame, count: fps), size: size, fps: fps)
        #expect(result.frames.count == 1)
        #expect(result.frames.first?.timestamp == Double(fps - 1) / Double(fps))
        let data = try #require(result.mp4)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let movie = AVURLAsset(url: url)
        let duration = try await movie.load(.duration)
        let video = try await movie.loadTracks(withMediaType: .video)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        #expect(abs(duration.seconds - 1) < 0.001)
        #expect(video.count == 1)
        #expect(audio.isEmpty)
    }

    @Test func timelineSamplesAtTheRequestedRateAndRepeatsIdleFrames() throws {
        let start = ContinuousClock.now
        var timeline = ScreenTimeline(size: CGSize(width: 640, height: 480))
        let first = try desktop()
        timeline.append(.init(time: start, observation: first, jpeg: Data([1])))
        let different = try screen()
        timeline.append(.init(time: start + .milliseconds(900), observation: different, jpeg: Data([2])))
        let samples = try #require(timeline.samples(from: start, through: start + .seconds(2), count: 6, fps: 3))
        #expect(samples.frames.count == 6)
        #expect(samples.frames.first?.changed == nil)
        #expect(samples.frames[3].changed == true)
        #expect(samples.frames.last?.changed == false)
        #expect(samples.frames.map { $0.jpeg?.first } == [1, 1, 1, 2, 2, 2])
        for (index, frame) in samples.frames.enumerated() {
            #expect(abs(frame.timestamp - Double(index) / 3) < 0.0001)
        }
        timeline.append(.init(time: start + .seconds(10), observation: first, jpeg: Data([3])))
        #expect(timeline.frames.count == 2)
        let feedback = try #require(timeline.samples(from: start, through: start + .seconds(10), count: 2))
        #expect(feedback.frames.map { $0.jpeg?.first } == [2, 3])
        #expect(feedback.duration == 5)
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
