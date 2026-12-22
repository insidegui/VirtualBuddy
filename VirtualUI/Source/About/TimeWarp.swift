import Foundation

/// A clock owned by the About window. Only visible time counts towards a trip.
struct TimeWarp {
    enum Era: Int, CaseIterable {
        case present, aqua, platinum, monochrome

        var previous: Era { Era(rawValue: rawValue - 1) ?? .present }
        var next: Era { Era(rawValue: rawValue + 1) ?? .present }
    }

    enum Phase: Equatable {
        case idle
        case entering
        case lingering
        case playing
        case pointing
        case closing
        case homecoming
    }

    private(set) var era: Era = .present
    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    private var automatic = false
    private(set) var guidedReturn = false

    var canNavigate: Bool { phase == .idle || phase == .lingering }
    var isAnimating: Bool { !canNavigate }

    var canPlay: Bool {
        guard era == .monochrome else { return false }
        switch phase {
        case .entering: return elapsed > Self.guestRevealDelay
        case .idle, .lingering, .pointing, .closing: return true
        case .homecoming, .playing: return false
        }
    }

    static let guestRevealDelay = 0.305

    var duration: TimeInterval {
        switch phase {
        case .idle, .playing: .infinity
        case .entering: 0.905
        case .lingering: 2.4
        case .pointing: era == .monochrome ? 1.314 : 0.324
        case .closing: guidedReturn ? 0.326 : 0.24
        case .homecoming: 2.75
        }
    }

    var progress: CGFloat { elapsed / duration }

    mutating func startGame() {
        guard canPlay else { return }
        transition(to: .playing)
    }

    mutating func finishGame(reduceMotion: Bool) {
        guard phase == .playing else { return }
        if reduceMotion {
            self = TimeWarp()
        } else {
            guidedReturn = true
            transition(to: .pointing)
        }
    }

    mutating func advance(manually: Bool, reduceMotion: Bool) {
        guard canNavigate else { return }
        if era == .present { automatic = true }
        if manually || reduceMotion { automatic = false }
        if reduceMotion {
            era = era.next
            transition(to: .idle)
        } else if era == .monochrome {
            guidedReturn = true
            transition(to: .pointing)
        } else {
            era = era.next
            transition(to: .entering)
        }
    }

    mutating func closeGuest(reduceMotion: Bool) {
        guard canNavigate, era != .present else { return }
        automatic = false
        if reduceMotion {
            era = era.previous
            transition(to: .idle)
        } else {
            transition(to: .closing)
        }
    }

    mutating func tick(_ seconds: TimeInterval) {
        guard phase != .idle, phase != .playing else { return }
        elapsed += seconds
        while elapsed >= duration {
            let remainder = elapsed - duration
            switch phase {
            case .idle, .playing: return
            case .entering:
                transition(to: automatic ? .lingering : .idle)
            case .lingering:
                advance(manually: false, reduceMotion: false)
            case .pointing:
                transition(to: .closing)
            case .closing:
                era = era.previous
                if guidedReturn {
                    transition(to: era == .present ? .homecoming : .pointing)
                } else {
                    transition(to: .idle)
                }
            case .homecoming:
                self = TimeWarp()
            }
            if phase != .idle { elapsed = remainder }
        }
    }

    private mutating func transition(to newPhase: Phase) {
        elapsed = 0
        phase = newPhase
    }
}
