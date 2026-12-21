import AVFoundation
import CoreImage
import Foundation

enum ScreenRecording {
    /// One window snapshot can take longer than a frame interval. Overlap
    /// requests, but always deliver their results in presentation order.
    @MainActor
    final class SnapshotQueue {
        private var pending = [Task<CIImage?, Error>]()
        private var previous: CIImage?

        func cancel() {
            for task in pending { task.cancel() }
            pending.removeAll()
            previous = nil
        }

        func next(index: Int, count: Int, capture: @escaping @MainActor (Int) async throws -> CIImage?) async throws -> CIImage {
            try Task.checkCancellation()
            while pending.count < min(3, count - index) {
                let slot = index + pending.count
                pending.append(Task { try await capture(slot) })
            }
            guard let first = pending.first else { throw ControlError(.failure, "Invalid video frame index.") }
            let image = try await withTaskCancellationHandler {
                try await first.value
            } onCancel: { [pending] in
                for task in pending { task.cancel() }
            }
            try Task.checkCancellation()
            pending.removeFirst()
            // A missed deadline repeats the previous image instead of
            // requesting a burst of late snapshots.
            if let image { previous = image }
            guard let previous else { throw ControlError(.invalidState, "The display isn’t ready.") }
            return previous
        }
    }

    /// Fit the guest in a landscape or portrait 4K frame. H.264 with 4:2:0
    /// chroma needs even dimensions, including for custom window sizes.
    static func outputSize(for display: CGSize, toFile: Bool) -> CGSize {
        let longEdge: CGFloat = toFile ? 3840 : 1280
        let shortEdge: CGFloat = toFile ? 2160 : 1280
        let scale = min(1, longEdge / max(display.width, display.height), shortEdge / min(display.width, display.height))
        return CGSize(width: max(2, Int((display.width * scale).rounded()) & ~1),
                      height: max(2, Int((display.height * scale).rounded()) & ~1))
    }

    static func fileBitRate(size: CGSize, fps: Int, duration: Int) -> Int {
        // Target ~7.5 Mbps for 1080p30. Adjacent frames share more detail at
        // higher rates. Leave 10% for encoder variation and container overhead.
        let target = Double(size.width * size.height) * 3.6 * sqrt(Double(fps) / 30)
        let budget = ControlRecording.byteLimit * 8 * 9 / 10 / duration
        return min(budget, max(750_000, Int(target.rounded())))
    }

    /// Pick from the samples actually encoded, including parts of a recording
    /// that have already rolled out of the stream's five-second history.
    static func representativeFrames(_ frames: [StreamFrame], fps: Int, byteBudget: Int) -> [ScreenMedia.Frame] {
        guard let last = frames.indices.last, frames[last].jpeg.count <= byteBudget else { return [] }

        // Compare against the start of each run so that gradual changes count.
        // For a steady view, prefer its middle to either edge of a transition.
        var runs = [Range<Int>]()
        var start = 0
        for index in frames.indices.dropFirst() {
            if frames[index].observation.differs(from: frames[start].observation) {
                runs.append(start..<index)
                start = index
            }
        }

        var selected = [last]
        var remaining = byteBudget - frames[last].jpeg.count
        if !runs.isEmpty, frames[0].jpeg.count <= remaining {
            selected.append(0)
            remaining -= frames[0].jpeg.count
        }

        // Favor lasting changes and views unlike anything already shown. On
        // equally distinct frames, spread the samples out across the movie.
        var candidates = runs.dropFirst().map { run in
            (index: run.lowerBound + run.count / 2, length: run.count)
        }
        while selected.count < 6 {
            var best: Int?
            var bestScore = (0, 0)
            for candidate in candidates where frames[candidate.index].jpeg.count <= remaining {
                let index = candidate.index
                var difference = Int.max
                var distance = Int.max
                for other in selected {
                    difference = min(difference, frames[index].observation.changedTileCount(from: frames[other].observation))
                    distance = min(distance, abs(index - other))
                    if difference == 0 { break }
                }
                let score = (difference * candidate.length, distance)
                if difference > 0, score > bestScore {
                    best = index
                    bestScore = score
                }
            }
            guard let best else { break }
            selected.append(best)
            remaining -= frames[best].jpeg.count
            candidates.removeAll { $0.index == best }
        }

        var previous: ScreenObservation?
        return selected.sorted().map { index in
            let frame = frames[index]
            let changed = previous.map { frame.observation.differs(from: $0) }
            previous = frame.observation
            // Idle displays reuse a sample. Use its position on the MP4 timeline.
            return .init(timestamp: Double(index) / Double(fps), jpeg: frame.jpeg, changed: changed)
        }
    }

    @concurrent static func encode(_ frames: [StreamFrame], size: CGSize, fps: Int) async throws -> ScreenMedia {
        let movie = try await write(size: size, fps: fps) { index in
            guard frames.indices.contains(index) else { return nil }
            guard let image = CIImage(data: frames[index].jpeg) else {
                throw ControlError(.failure, "Couldn’t decode the screen recording frame.")
            }
            return image
        }
        let previews = representativeFrames(frames, fps: fps, byteBudget: ScreenMedia.byteLimit - movie.byteCount)
        guard !previews.isEmpty else { throw ControlError(.unsupported, "Try a shorter recording.") }
        guard let data = try movie.contents?.readToEnd(), data.count == movie.byteCount else {
            throw ControlError(.failure, "Couldn’t read the screen recording.")
        }
        let result = ScreenMedia(width: movie.width, height: movie.height, frames: previews, duration: movie.duration,
                                 fps: fps, videoByteCount: data.count, mp4: data)
        _ = try result.validatedByteCount()
        return result
    }

    /// Pull one sample at a time so file recordings have bounded memory use.
    /// The open descriptor remains readable after the private scratch directory is removed.
    @concurrent static func write(size: CGSize, fps: Int, fileDuration: Int? = nil,
                                  next: @Sendable (Int) async throws -> CIImage?) async throws -> ControlRecording {
        try Task.checkCancellation()
        let bitRate: Int
        if let fileDuration {
            guard ControlRecording.durationRange.contains(fileDuration), ControlRecording.frameRate.contains(fps) else {
                throw ControlError(.failure, "Invalid recording duration or frame rate.")
            }
            bitRate = fileBitRate(size: size, fps: fps, duration: fileDuration)
        } else {
            guard ScreenCaptureRequest.frameRate.contains(fps) else { throw ControlError(.failure, "Invalid frame rate.") }
            bitRate = 3_000_000
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("screen.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = Int(size.width), height = Int(size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate,
                                              AVVideoAllowFrameReorderingKey: fileDuration == nil,
                                              AVVideoExpectedSourceFrameRateKey: fps]
        ])
        input.expectsMediaDataInRealTime = fileDuration != nil
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let failure = ControlError(.failure, "Couldn’t encode the screen recording.")
        var pool: CVPixelBufferPool?
        guard writer.canAdd(input) else { throw failure }
        writer.add(input)
        guard writer.startWriting() else { throw failure }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        var context: CIContext?
        let startedAt = Date()
        let tooLarge = ControlError(.unsupported, "The recording exceeded 1 GiB. Try a shorter duration or lower frame rate.")
        var index = 0
        while let image = try await next(index) {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now + .seconds(20)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw failure }
                try await Task.sleep(for: .milliseconds(10))
            }
            try autoreleasepool {
                guard image.extent.size == size else { throw failure }
                // File recordings wrap the original immutable ScreenCaptureKit
                // buffer. Only compressed previews need a render pass.
                let buffer: CVPixelBuffer
                if let source = image.pixelBuffer {
                    buffer = source
                } else {
                    if pool == nil {
                        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else {
                            throw failure
                        }
                        context = CIContext(options: [.cacheIntermediates: false])
                    }
                    var rendered: CVPixelBuffer?
                    guard let pool, let context,
                          CVPixelBufferPoolCreatePixelBuffer(nil, pool, &rendered) == kCVReturnSuccess, let rendered else {
                        throw failure
                    }
                    context.render(image, to: rendered)
                    buffer = rendered
                }
                // A pixel-buffer adaptor infers duration from adjacent timestamps.
                // Explicit timing also gives a single-frame movie its full duration.
                let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(fps)),
                                                presentationTimeStamp: CMTime(value: Int64(index), timescale: Int32(fps)),
                                                decodeTimeStamp: .invalid)
                let format = try CMVideoFormatDescription(imageBuffer: buffer)
                let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
                guard input.append(sample) else { throw failure }
            }
            index += 1
            if index.isMultiple(of: fps) {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard let bytes = attributes[.size] as? NSNumber else { throw failure }
                guard bytes.intValue <= ControlRecording.byteLimit else { throw tooLarge }
            }
        }
        guard index > 0 else { throw failure }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(index), timescale: Int32(fps)))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw failure }
        let contents = try FileHandle(forReadingFrom: url)
        let count = try contents.seekToEnd()
        guard count > 0 else { throw failure }
        guard count <= ControlRecording.byteLimit else { throw tooLarge }
        try contents.seek(toOffset: 0)
        return ControlRecording(width: width, height: height, startedAt: startedAt, duration: Double(index) / Double(fps),
                                fps: fps, byteCount: Int(count), contents: contents)
    }
}
