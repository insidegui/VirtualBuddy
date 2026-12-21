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
    private enum Source {
        case live(SCStream)
        case minimized(SCContentFilter, SCStreamConfiguration)
    }
    private let source: Source
    private let output: StreamOutput
    private var reader: Task<Void, Never>?
    private var failure: ControlError?
    private let recordsToFile: Bool
    private var latestVideoImage: CIImage?
    var usesSnapshots: Bool {
        if case .minimized = source { return true }
        return false
    }
    private(set) var timeline: ScreenTimeline
    private var tracker: InputFeedbackTracker?
    private let validate: @MainActor () throws -> Void

    init(session: VirtualMachineSessionUI, display: DisplayGeometry, fileFPS: Int? = nil,
         validate: @escaping @MainActor () throws -> Void) async throws {
        recordsToFile = fileFPS != nil
        let size = ScreenRecording.outputSize(for: display.size, toFile: recordsToFile)
        timeline = ScreenTimeline(size: size)
        self.validate = validate
        let (filter, config) = try await VMDisplayCapture.configuration(for: session, geometry: display, output: size)
        try validate()
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(fileFPS ?? ScreenCaptureRequest.frameRate.upperBound))
        // Allow for surfaces in flight to the video encoder.
        config.queueDepth = recordsToFile ? 5 : 3
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        output = StreamOutput(size: size)
        if display.minimized {
            // SCStream suspends when the window is in the Dock. Independent window
            // screenshots still update, and use the same crop, scale and identity checks.
            source = .minimized(filter, config)
        } else {
            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "VirtualBuddy.ScreenStream", qos: .userInitiated))
            source = .live(stream)
        }
    }

    func start() async throws {
        try check()
        // The writer schedules minimized snapshots on the movie's own clock.
        if recordsToFile && usesSnapshots { return }
        reader = Task { [weak self, source, output] in
            do {
                switch source {
                case .live:
                    for await sample in output.samples.stream {
                        guard let self else { return }
                        if self.recordsToFile {
                            try self.check()
                            self.latestVideoImage = sample.image
                        } else {
                            try await self.accept(output.frame(from: sample.image, at: sample.time))
                        }
                    }
                    throw ControlError(.invalidState, "Screen capture was interrupted.")
                case .minimized(let filter, let configuration):
                    while let self {
                        try self.check()
                        let time = ContinuousClock.now
                        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                        try self.check()
                        try await self.accept(output.frame(from: CIImage(cgImage: image), at: time))
                        try await Task.sleep(until: time + .milliseconds(100), clock: .continuous)
                    }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.failure = error as? ControlError ?? ControlError(.invalidState, "Screen capture was interrupted.")
                self.stop()
            }
        }
        if case .live(let stream) = source { try await stream.startCapture() }
        let deadline = ContinuousClock.now + .seconds(3)
        while timeline.frames.isEmpty && latestVideoImage == nil {
            try check()
            guard ContinuousClock.now < deadline else { throw ControlError(.invalidState, "The display isn’t ready for capture.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try check()
    }

    func videoImage() async throws -> CIImage {
        try check()
        guard case .minimized(let filter, let configuration) = source else {
            // Live streams only send changed frames. Reuse the last image on a static display.
            guard let latestVideoImage else { throw ControlError(.invalidState, "The display isn’t ready.") }
            return latestVideoImage
        }
        let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration)
        // The owner revalidates when consuming the snapshot in presentation order.
        try Task.checkCancellation()
        guard sample.isValid, let buffer = sample.imageBuffer else {
            throw ControlError(.invalidState, "Couldn’t capture the minimized display.")
        }
        return CIImage(cvPixelBuffer: buffer)
    }

    func stop() {
        guard let reader else { return }
        self.reader = nil
        reader.cancel()
        output.samples.continuation.finish()
        if case .live(let stream) = source { stream.stopCapture(completionHandler: nil) }
    }

    private func accept(_ frame: StreamFrame) throws {
        try check()
        timeline.append(frame)
        tracker?.update(frame.observation)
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
    let samples = AsyncStream.makeStream(of: (image: CIImage, time: ContinuousClock.Instant).self, bufferingPolicy: .bufferingNewest(1))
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
        samples.continuation.yield((CIImage(cvPixelBuffer: buffer), .now))
    }

    @concurrent func frame(from image: CIImage, at time: ContinuousClock.Instant) async throws -> StreamFrame {
        let color = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard image.extent.size == size,
              let pixels = context.createCGImage(image, from: image.extent, format: .BGRA8, colorSpace: color),
              let observation = try? ScreenObservation(pixels),
              let data = context.jpegRepresentation(of: image, colorSpace: color, options: [quality: 0.86]) else {
            throw ControlError(.invalidState, "Couldn’t capture the display.")
        }
        return StreamFrame(time: time, observation: observation, jpeg: data)
    }
}
