import Foundation

/// Status reserves the identifier of the next run, so even a launch that
/// finishes before the first wait cannot be mistaken for an earlier run.
@MainActor
public final class DebugRunActivity {
    public enum Phase: String, Sendable {
        case pending, waitingForGuest, checkingProvisioning, preparingSymbols, deploying
        case waitingForDebugger, connected, failed, ended

        public var isWaiting: Bool { self != .connected && self != .failed && self != .ended }
    }

    public struct Run: Sendable {
        public let id: UUID
        public let binding: UUID
        public fileprivate(set) var phase: Phase
        public fileprivate(set) var failedDuring: Phase?
    }

    public init() {}

    private var upcoming = [UUID: UUID]()
    private var runs = [UUID: Run]()
    private var completed = [UUID]()

    public func nextRun(for binding: UUID) -> UUID {
        if let existing = upcoming[binding] { return existing }
        let id = UUID()
        upcoming[binding] = id
        return id
    }

    public func run(_ id: UUID, for binding: UUID) -> Run? {
        if upcoming[binding] == id { return Run(id: id, binding: binding, phase: .pending) }
        guard let run = runs[id], run.binding == binding else { return nil }
        return run
    }

    func begin(binding: UUID) -> UUID {
        let id = upcoming.removeValue(forKey: binding) ?? UUID()
        runs[id] = Run(id: id, binding: binding, phase: .waitingForGuest)
        return id
    }

    func update(_ id: UUID, _ phase: Phase) {
        guard var run = runs[id], run.phase != .ended, run.phase != .failed else { return }
        if phase == .failed { run.failedDuring = run.phase }
        run.phase = phase
        runs[id] = run
        if phase == .failed || phase == .ended {
            completed.append(id)
            if completed.count > 64 { runs.removeValue(forKey: completed.removeFirst()) }
        }
    }
}
