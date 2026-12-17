import Foundation
import MacDebugProtocol

struct InputObservation: Codable, Sendable {
    enum Condition: String, CaseIterable, Codable, Sendable {
        case changed, stable
        case stableAfterChange = "stable_after_change"
    }

    var until: Condition
    var timeout: Double = 5
    var frames: Int = 0

    var isValid: Bool {
        timeout > 0 && timeout <= Double(AutomationRequest.timeoutRange.upperBound) && (0...8).contains(frames)
    }
}

enum ScreenCaptureRequest: Codable, Sendable {
    case observe(duration: Int, fps: Int, recent: Bool)
    case record(duration: Int, fps: Int)

    var isValid: Bool {
        switch self {
        case .observe(let duration, let fps, _):
            (1...5).contains(duration) && (1...10).contains(fps) && duration * fps <= 12
        case .record(let duration, let fps):
            (1...10).contains(duration) && (1...10).contains(fps)
        }
    }
}

/// Bytes travel separately from the socket's small JSON envelope. The CLI
/// recombines them for JSON output. The MCP helper emits individual content blocks.
struct ScreenMedia: Codable, Sendable {
    static let byteLimit = 16 * 1024 * 1024

    struct Frame: Codable, Sendable {
        let timestamp: Double
        let byteCount: Int
        var changed: Bool?
        var jpeg: Data?

        init(timestamp: Double, jpeg: Data, changed: Bool? = nil) {
            self.timestamp = timestamp
            self.byteCount = jpeg.count
            self.changed = changed
            self.jpeg = jpeg
        }
    }

    let width: Int
    let height: Int
    var frames: [Frame]
    var duration: Double?
    var fps: Int?
    var videoByteCount: Int?
    var mp4: Data?

    func validatedByteCount() throws -> Int {
        guard (1...12).contains(frames.count), frames.allSatisfy({ (1...Self.byteLimit).contains($0.byteCount) }),
              videoByteCount.map({ (1...Self.byteLimit).contains($0) }) ?? true else {
            throw AutomationFailure("Invalid media size.")
        }
        let total = frames.reduce(videoByteCount ?? 0) { $0 + $1.byteCount }
        guard (1...Self.byteLimit).contains(total) else { throw AutomationFailure("Media exceeds the size limit.") }
        return total
    }

    mutating func detachBytes() throws -> Data {
        let count = try validatedByteCount()
        var bytes = Data(capacity: count)
        for i in frames.indices {
            guard let jpeg = frames[i].jpeg, jpeg.count == frames[i].byteCount else { throw AutomationFailure("Missing frame.") }
            bytes.append(jpeg)
            frames[i].jpeg = nil
        }
        if let mp4 { bytes.append(mp4) }
        mp4 = nil
        guard bytes.count == count else { throw AutomationFailure("Missing media.") }
        return bytes
    }

    mutating func attachBytes(_ bytes: Data) throws {
        guard try bytes.count == validatedByteCount() else { throw AutomationFailure("Incomplete media.") }
        var position = bytes.startIndex
        for i in frames.indices {
            let end = position + frames[i].byteCount
            frames[i].jpeg = bytes.subdata(in: position..<end)
            position = end
        }
        if videoByteCount != nil { mp4 = bytes.subdata(in: position..<bytes.endIndex) }
    }
}

extension DebugSocket {
    /// Both clients validate the declared size before reading the binary payload.
    func readScreenData(count: Int) async throws -> Data {
        var data = Data(capacity: count)
        while data.count < count {
            let chunk = try await read(upTo: min(256 * 1024, count - data.count))
            guard !chunk.isEmpty else { throw AutomationFailure("Incomplete screen data.") }
            data.append(chunk)
        }
        return data
    }
}
