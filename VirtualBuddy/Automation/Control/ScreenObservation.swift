import CoreGraphics
import Foundation

/// Reduce each frame to a coarse grid. Only process-local hashes of the tiles
/// survive sampling, never the pixels or PNGs from previous screenshots.
struct ScreenObservation: Sendable {
    let isCandidate: Bool
    private let tiles: [Int]

    @concurrent static func analyze(_ image: CGImage) async throws -> Self {
        try Task.checkCancellation()
        return try Self(image)
    }

    init(_ image: CGImage) throws {
        let width = 160, height = 96
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw ControlError(.failure, "Couldn’t sample the screen.")
        }

        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        defer { withExtendedLifetime(context) {} }

        var hashes = [Int]()
        hashes.reserveCapacity(width * height / 16)
        var dark = 0, outside = 0, colored = 0
        var minLight = 255, maxLight = 0
        for row in stride(from: 0, to: height, by: 4) {
            for column in stride(from: 0, to: width, by: 4) {
                var hash = Hasher()
                for y in row..<(row + 4) {
                    for x in column..<(column + 4) {
                        let p = bytes.advanced(by: (y * width + x) * 4)
                        let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
                        let light = (r + 2 * g + b) / 4
                        minLight = min(minLight, light)
                        maxLight = max(maxLight, light)
                        if light < 22 {
                            dark += 1
                        } else {
                            if max(r, g, b) - min(r, g, b) > 32 { colored += 1 }
                            if abs(x - width / 2) > width / 5 || abs(y - height / 2) > height / 4 {
                                outside += 1
                            }
                        }
                        hash.combine(UInt16((r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)))
                    }
                }
                hashes.append(hash.finalize())
            }
        }
        tiles = hashes

        // The macOS logo and progress bar are monochrome and confined to the
        // middle of a black display. A motionless progress bar is still booting.
        let pixels = width * height
        let splash = dark > pixels * 9 / 10 && outside < pixels / 100 && colored < pixels / 200
        isCandidate = maxLight - minLight >= 24 && !splash
    }

    // A blinking insertion point or a menu bar clock can change a few tiles.
    private static let changeThreshold = 5

    func differs(from other: Self) -> Bool {
        changedTileCount(from: other, limit: Self.changeThreshold) > 0
    }

    /// Ignore the same small differences for waits and recording previews.
    func changedTileCount(from other: Self, limit: Int = .max) -> Int {
        var count = 0
        for i in tiles.indices where tiles[i] != other.tiles[i] {
            count += 1
            if count >= limit { break }
        }
        return count >= Self.changeThreshold ? count : 0
    }
}

/// Tokens refer to recent screenshots of one live display. They don't reveal
/// whether two machines are displaying the same content.
struct ScreenHistory {
    private var entries = [(id: UUID, observation: ScreenObservation, time: ContinuousClock.Instant)]()

    mutating func insert(_ observation: ScreenObservation, now: ContinuousClock.Instant = .now) -> UUID {
        let id = UUID()
        if entries.count == 8 { entries.removeFirst() }
        entries.append((id, observation, now))
        return id
    }

    func lookup(_ id: UUID, now: ContinuousClock.Instant = .now) -> ScreenObservation? {
        entries.first { $0.id == id && now - $0.time < .seconds(300) }?.observation
    }
}

struct ScreenWaitTracker {
    enum Goal {
        case display, interactive, stable, changed(ScreenObservation?)
    }

    private(set) var goal: Goal
    private var anchor: (observation: ScreenObservation, time: ContinuousClock.Instant)?

    init(_ goal: Goal) { self.goal = goal }

    mutating func reset() { anchor = nil }

    /// Compare with the start of a quiet interval so that slow animations don't
    /// look stable merely because consecutive samples are similar.
    mutating func matches(_ sample: ScreenObservation, connected: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        switch goal {
        case .display: return true
        case .changed(let baseline):
            if let baseline { return sample.differs(from: baseline) }
            // Keep the first frame even if resizing resets the quiet interval.
            goal = .changed(sample)
            return false
        case .interactive, .stable:
            guard sample.isCandidate else {
                anchor = nil
                return false
            }
            if case .interactive = goal, connected { return true }
            if let anchor {
                switch goal {
                case .interactive:
                    // Allow animated desktops. Require sustained, non-startup content.
                    return now - anchor.time >= .milliseconds(750)
                case .stable where !sample.differs(from: anchor.observation):
                    return now - anchor.time >= .milliseconds(900)
                default: break
                }
            }
            anchor = (sample, now)
            return false
        }
    }
}
