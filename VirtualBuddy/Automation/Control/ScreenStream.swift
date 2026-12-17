import CoreImage
import Foundation
import ImageIO
import ScreenCaptureKit
import VirtualUI

struct StreamFrame: Sendable {
    let time: ContinuousClock.Instant
    let observation: ScreenObservation
    let jpeg: Data
}

/// A small, time- and byte-bounded record of one live display. Nothing in
/// this buffer holds on to ScreenCaptureKit's pool of reusable IOSurfaces.
struct ScreenTimeline {
    private(set) var frames = [StreamFrame]()
    private var bytes = 0
    let size: CGSize

    mutating func append(_ sample: StreamFrame) {
        frames.append(sample)
        bytes += sample.jpeg.count
        // Keep the image visible at the left edge of the five-second window,
        // even when it was the last update before a long idle period.
        while frames.count > 1,
              sample.time - frames[1].time >= .seconds(5) || frames.count > 51 || bytes > ScreenMedia.byteLimit {
            bytes -= frames.removeFirst().jpeg.count
        }
    }

    init(size: CGSize) { self.size = size }

    /// A static display produces no new frames. Sample the last visible image
    /// at each requested time, including during periods of inactivity.
    func samples(from start: ContinuousClock.Instant, through end: ContinuousClock.Instant,
                 count: Int, fps: Int? = nil) -> ScreenMedia? {
        guard let first = frames.first, count > 0, end >= first.time, end >= start else { return nil }
        let from = max(first.time, start, end - .seconds(5))
        // Fixed-rate captures cover [start, end). Feedback instead spans both
        // endpoints so the caller can compare the before and after states.
        let interval = fps.map { Duration.seconds(1) / $0 } ?? (end - from) / max(1, count - 1)
        var previous: ScreenObservation?
        let items: [ScreenMedia.Frame] = (0..<count).compactMap { index in
            let instant = count == 1 && fps == nil ? end : from + interval * index
            guard instant <= end, let sample = frames.last(where: { $0.time <= instant }) else { return nil }
            let changed = previous.map { sample.observation.differs(from: $0) }
            previous = sample.observation
            return .init(timestamp: (instant - from) / .seconds(1), jpeg: sample.jpeg, changed: changed)
        }
        return ScreenMedia(width: Int(size.width), height: Int(size.height), frames: items,
                           duration: (end - from) / .seconds(1), fps: fps)
    }
}

/// Capturing a transition and waiting for it to settle are distinct phases.
/// A quiet display before the first change must never satisfy both.
struct InputFeedbackTracker {
    let baseline: ScreenObservation
    private(set) var changed = false
    private var stability = ScreenWaitTracker(.stable)

    init(baseline: ScreenObservation) { self.baseline = baseline }

    mutating func update(_ observation: ScreenObservation) {
        if !changed && observation.differs(from: baseline) {
            changed = true
            stability.reset()
        }
    }

    mutating func matches(_ condition: InputObservation.Condition, sample: ScreenObservation,
                          now: ContinuousClock.Instant = .now) -> Bool {
        update(sample)
        if condition == .changed { return changed }
        if condition == .stableAfterChange && !changed { return false }
        return stability.matches(sample, connected: false, now: now)
    }
}

@available(macOS 14.4, *)
@MainActor
final class ScreenStream {
    private let stream: SCStream
    private let output: StreamOutput
    private var reader: Task<Void, Never>?
    private var failure: ControlError?
    private(set) var timeline: ScreenTimeline
    private var tracker: InputFeedbackTracker?
    private let validate: @MainActor () throws -> Void

    init(session: VirtualMachineSessionUI, display: DisplayGeometry, validate: @escaping @MainActor () throws -> Void) async throws {
        let scaled = DisplayGeometry.scaledSize(display.size, limit: 1280)
        // H.264 with 4:2:0 chroma requires even dimensions.
        let size = CGSize(width: max(2, Int(scaled.width) & ~1), height: max(2, Int(scaled.height) & ~1))
        timeline = ScreenTimeline(size: size)
        self.validate = validate
        let (filter, config) = try await VMDisplayCapture.configuration(for: session, geometry: display, output: size)
        try validate()
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.queueDepth = 3
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        output = StreamOutput(size: size)
        stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "VirtualBuddy.ScreenStream", qos: .userInitiated))
    }

    func start() async throws {
        try check()
        reader = Task { [weak self, output] in
            for await frame in output.samples.stream {
                guard let self, !Task.isCancelled else { return }
                do { try self.validate() } catch {
                    self.failure = error as? ControlError ?? ControlError(.invalidState, "Screen capture was interrupted.")
                    self.stop()
                    return
                }
                self.timeline.append(frame)
                self.tracker?.update(frame.observation)
            }
            self?.failure = ControlError(.invalidState, "Screen capture was interrupted.")
        }
        try await stream.startCapture()
        let deadline = ContinuousClock.now + .seconds(3)
        while timeline.frames.isEmpty {
            try check()
            guard ContinuousClock.now < deadline else { throw ControlError(.invalidState, "The display isn’t ready for capture.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check()
    }

    func stop() {
        guard let reader else { return }
        self.reader = nil
        reader.cancel()
        output.samples.continuation.finish()
        stream.stopCapture(completionHandler: nil)
    }

    func check() throws {
        try Task.checkCancellation()
        try validate()
        if let failure { throw failure }
    }

    func current() throws -> StreamFrame {
        try check()
        guard let frame = timeline.frames.last else { throw ControlError(.invalidState, "The display isn’t ready.") }
        return frame
    }

    func wait(until deadline: ContinuousClock.Instant) async throws {
        // Check liveness even when the display is idle and no frames arrive.
        while ContinuousClock.now < deadline {
            try check()
            try await Task.sleep(until: min(deadline, .now + .milliseconds(100)), clock: .continuous)
        }
        try check()
    }

    func beginFeedback() throws {
        tracker = InputFeedbackTracker(baseline: try current().observation)
    }

    func wait(for observation: InputObservation) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(observation.timeout)
        while true {
            let sample = try current()
            if tracker?.matches(observation.until, sample: sample.observation) == true { return true }
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(50)), clock: .continuous)
        }
    }
}

@available(macOS 14.4, *)
private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let samples = AsyncStream.makeStream(of: StreamFrame.self, bufferingPolicy: .bufferingNewest(2))
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let size: CGSize

    init(size: CGSize) { self.size = size }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        samples.continuation.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        if status == .blank || status == .stopped || status == .suspended {
            samples.continuation.finish()
            return
        }
        guard status == .complete, let buffer = sampleBuffer.imageBuffer else { return }
        let time = ContinuousClock.now
        let image = CIImage(cvPixelBuffer: buffer)
        let color = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard image.extent.size == size,
              let pixels = context.createCGImage(image, from: image.extent, format: .BGRA8, colorSpace: color),
              let observation = try? ScreenObservation(pixels),
              let data = context.jpegRepresentation(of: image, colorSpace: color, options: [quality: 0.86]) else {
            samples.continuation.finish()
            return
        }
        samples.continuation.yield(StreamFrame(time: time, observation: observation, jpeg: data))
    }
}
