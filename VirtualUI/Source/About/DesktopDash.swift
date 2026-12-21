import Foundation

/// One point per logical pixel. Obstacles move left past Clarus's fixed position.
struct DesktopDash {
    static let title = "Clarus Dash"
    static let width = 348
    static let height = 300
    static let ground = 232
    static let playerX = 66
    static let jumpDuration = 0.78
    static let diskBonus = 128

    enum Phase { case ready, running, crashed }
    enum Sound: CaseIterable { case jump, disk, crash }
    enum Hazard: CaseIterable {
        case bomb, trash, sadMac

        var height: Double {
            switch self {
            case .bomb: 22 // The fuse is harmless.
            case .trash: 28
            case .sadMac: 32
            }
        }
    }

    struct Obstacle {
        let hazard: Hazard
        var x: Double
        var hasDisk: Bool
    }

    private(set) var phase = Phase.ready
    private(set) var time: TimeInterval = 0
    private(set) var distance: Double = 0
    private(set) var obstacles = [Obstacle(hazard: .bomb, x: 294, hasDisk: true)]
    private(set) var disks = 0
    private(set) var best = 0
    private(set) var pickupTime: TimeInterval?
    private(set) var night: Double = 0
    private var jumpRemaining: TimeInterval = 0
    private var jumpBuffered = false
    // World coordinates keep spawning independent of whether the preceding
    // obstacle is still on screen at the highest speeds.
    private var nextObstacleX: Double = 538

    var score: Int { Int(distance / 5) + disks * Self.diskBonus }
    var speed: Double { min(246, 146 + distance / 56) }
    var elevation: Double {
        let t = jumpRemaining / Self.jumpDuration
        return 4 * 82 * t * (1 - t)
    }

    @discardableResult
    mutating func jump() -> Sound? {
        if phase == .crashed {
            let record = best
            self = DesktopDash()
            best = record
        }
        phase = .running
        guard jumpRemaining == 0 else {
            // A tap just before touchdown carries through to the next stride.
            jumpBuffered = jumpRemaining <= 0.09
            return nil
        }
        jumpRemaining = Self.jumpDuration
        return .jump
    }

    @discardableResult
    mutating func step(_ delta: TimeInterval) -> Sound? {
        guard phase != .crashed else { return nil }
        guard phase == .running else {
            time += delta
            return nil
        }

        var sound: Sound?
        // Bound both catch-up and collision steps when a frame is missed.
        var remaining = min(delta, 0.1)
        while remaining > 0 {
            let dt = min(remaining, 1.0 / 120)
            remaining -= dt
            time += dt
            jumpRemaining = max(0, jumpRemaining - dt)
            if jumpRemaining == 0 && jumpBuffered {
                jumpBuffered = false
                sound = jump()
            }

            let travel = speed * dt
            distance += travel
            // Each megabyte copied toggles the classic Invert Screen effect.
            let dark = !(score / 1024).isMultiple(of: 2)
            night = dark ? min(1, night + dt) : max(0, night - dt)
            for i in obstacles.indices {
                obstacles[i].x -= travel
                let separation = abs(obstacles[i].x - Double(Self.playerX))
                if separation < 22 && elevation < obstacles[i].hazard.height - 3 {
                    phase = .crashed
                    best = max(best, score)
                    return .crash
                }
                if obstacles[i].hasDisk && separation < 22 && elevation > 65 {
                    obstacles[i].hasDisk = false
                    disks += 1
                    pickupTime = time
                    sound = .disk
                }
            }
            obstacles.removeAll { $0.x < -24 }
            if nextObstacleX - distance <= Double(Self.width + 24) {
                let hazard = Hazard.allCases.randomElement() ?? .bomb
                obstacles.append(Obstacle(hazard: hazard, x: nextObstacleX - distance, hasDisk: Bool.random()))
                // Even at top speed, leave time to land and jump again.
                nextObstacleX += speed * Double.random(in: 1.13...1.65)
            }
        }
        return sound
    }
}
