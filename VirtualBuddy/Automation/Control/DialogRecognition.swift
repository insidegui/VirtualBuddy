import Foundation

/// Only the current recognition pass needs text. All bounds are normalized to the
/// guest display with the origin at its top left, independent of the capture scale.
struct ScreenText: Sendable {
    let label: String
    let confidence: Float
    let bounds: CGRect

    init(_ text: String, confidence: Float, bounds: CGRect) {
        label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.confidence = confidence
        self.bounds = bounds
    }
}

struct DialogDefinition<Role: Hashable & Sendable>: Sendable {
    struct Element: Sendable {
        let role: Role
        let labels: Set<String>
        var required = true
    }

    struct Variant: Sendable {
        let elements: [Element]
        let minimumConfidence: Float
        let fits: @Sendable ([Role: CGRect]) -> Bool
    }

    let variants: [Variant]
}

struct DialogMatch<Role: Hashable & Sendable>: Sendable {
    let variant: Int
    let bounds: [Role: CGRect]
    let capturedAt: ContinuousClock.Instant

    func agrees(with other: Self) -> Bool {
        guard variant == other.variant, bounds.count == other.bounds.count else { return false }
        return bounds.allSatisfy { role, rect in
            guard let next = other.bounds[role] else { return false }
            // A small OCR jitter is acceptable, but never move the target outside
            // either label, even on displays where the text occupies very few pixels.
            return abs(next.midX - rect.midX) <= min(0.005, rect.width / 4)
                && abs(next.midY - rect.midY) <= min(0.005, rect.height / 4)
                && rect.intersection(next).width >= max(rect.width, next.width) * 0.65
                && rect.intersection(next).height >= max(rect.height, next.height) * 0.65
        }
    }
}

enum DialogObservation<Role: Hashable & Sendable>: Sendable {
    enum Uncertainty: Sendable { case unreadable, incomplete, ambiguous }
    case absent
    case inconclusive(Uncertainty)
    case match(DialogMatch<Role>)
}

enum DialogMatcher {
    static func evaluate<Role>(_ definition: DialogDefinition<Role>, in text: [ScreenText],
                               capturedAt: ContinuousClock.Instant) -> DialogObservation<Role> {
        guard !text.isEmpty else { return .inconclusive(.unreadable) }
        var result: DialogMatch<Role>?
        var partial = false
        for (index, variant) in definition.variants.enumerated() {
            var bounds = [Role: CGRect]()
            var valid = true
            for element in variant.elements {
                let candidates = text.filter { element.labels.contains($0.label) }
                guard let candidate = candidates.first else {
                    if element.required { valid = false }
                    continue
                }
                partial = true
                guard candidates.count == 1 else { return .inconclusive(.ambiguous) }
                guard candidate.confidence >= variant.minimumConfidence,
                      !candidate.bounds.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(candidate.bounds) else {
                    valid = false
                    continue
                }
                bounds[element.role] = candidate.bounds
            }
            guard valid, !bounds.isEmpty, variant.fits(bounds) else { continue }
            guard result == nil else { return .inconclusive(.ambiguous) }
            result = DialogMatch(variant: index, bounds: bounds, capturedAt: capturedAt)
        }
        if let result { return .match(result) }
        return partial ? .inconclusive(.incomplete) : .absent
    }
}

/// Scoped to one observation on one display. Compare against the first sample
/// so a slowly moving dialog can't pass by drifting a little on every frame.
struct DialogTracker<Role: Hashable & Sendable> {
    private var lastCapture: ContinuousClock.Instant?
    private var anchor: DialogMatch<Role>?
    private let interval: Duration

    init(stableFor interval: Duration = .milliseconds(250)) {
        self.interval = interval
    }

    init?(baseline: DialogObservation<Role>, appearedAfter request: ContinuousClock.Instant,
          stableFor interval: Duration = .milliseconds(250)) {
        guard case .absent = baseline else { return nil }
        self.init(stableFor: interval)
        lastCapture = request
    }

    mutating func update(_ sample: DialogObservation<Role>, capturedAt: ContinuousClock.Instant) -> DialogMatch<Role>? {
        if let lastCapture, capturedAt <= lastCapture { return nil }
        lastCapture = capturedAt
        guard case .match(let match) = sample, match.capturedAt == capturedAt else {
            anchor = nil
            return nil
        }
        guard let anchor, anchor.agrees(with: match) else {
            self.anchor = match
            return nil
        }
        return capturedAt - anchor.capturedAt >= interval ? match : nil
    }
}
