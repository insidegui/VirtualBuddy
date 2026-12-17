import AVFoundation
import CoreImage
import Foundation

enum ScreenRecording {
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

    /// Only explicit recording requests touch disk. Keep the writer's scratch
    /// file private and return the finished movie through the authenticated socket.
    @concurrent static func encode(_ frames: [StreamFrame], size: CGSize, fps: Int) async throws -> ScreenMedia {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("screen.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = Int(size.width), height = Int(size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000,
                                              AVVideoExpectedSourceFrameRateKey: fps]
        ])
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let failure = ControlError(.failure, "Couldn’t encode the screen recording.")
        var pool: CVPixelBufferPool?
        guard !frames.isEmpty, writer.canAdd(input),
              CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess, let pool else {
            throw failure
        }
        writer.add(input)
        guard writer.startWriting() else { throw failure }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.cacheIntermediates: false])
        let deadline = ContinuousClock.now + .seconds(20)
        for (index, frame) in frames.enumerated() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw failure }
                try await Task.sleep(for: .milliseconds(10))
            }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
                      let image = CIImage(data: frame.jpeg), image.extent.size == size else { throw failure }
                context.render(image, to: buffer)
                // A pixel-buffer adaptor infers duration from adjacent timestamps.
                // Explicit timing also gives a single-frame movie its full duration.
                let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(fps)),
                                                presentationTimeStamp: CMTime(value: Int64(index), timescale: Int32(fps)),
                                                decodeTimeStamp: .invalid)
                let format = try CMVideoFormatDescription(imageBuffer: buffer)
                let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
                guard input.append(sample) else { throw failure }
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames.count), timescale: Int32(fps)))
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw failure }
        let data = try Data(contentsOf: url)
        let previews = representativeFrames(frames, fps: fps, byteBudget: ScreenMedia.byteLimit - data.count)
        guard !previews.isEmpty else { throw ControlError(.unsupported, "Try a shorter recording.") }
        let result = ScreenMedia(width: width, height: height, frames: previews, duration: Double(frames.count) / Double(fps),
                                 fps: fps, videoByteCount: data.count, mp4: data)
        _ = try result.validatedByteCount()
        return result
    }
}
