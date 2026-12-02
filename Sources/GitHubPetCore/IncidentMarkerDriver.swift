import Foundation

/// When the incident marker may move, and its one clock (#179, incident-marker.md, Eligibility and Clock).
///
/// One predicate gates both burst creation and ambient playback:
/// `animate = shown AND visible AND NOT suppressed`. Every trigger recomputes it from current state; an
/// opposite notification alone never restarts motion. The epoch (u = 0) is set when the marker first
/// appears for the current incident and only the static → ambient entry re-seats it. A burst is cancelled
/// and consumed by hiding or suppression, and an event that arrives while the marker can't animate is
/// never replayed.
public struct IncidentMarkerDriver: Equatable, Sendable {
    public enum Eligibility: String, Equatable, Sendable {
        /// No fresh, confirmed, unresolved incident.
        case notShown
        /// The marker shows but the pet can't be seen: no animations and no timers.
        case hidden
        /// The pet can be seen but motion is suppressed (Reduce Motion, quiet hours, snooze).
        case still
        case animate
    }

    public private(set) var eligibility: Eligibility = .notShown
    /// Host-independent epoch on the app clock: u = date − epoch.
    public private(set) var epoch: Date?
    public private(set) var burst: IncidentMarker.Burst?
    public private(set) var entryStart: Date?
    var spec: IncidentMarkerSpec

    public init(spec: IncidentMarkerSpec = .standard) { self.spec = spec }

    public static func eligibility(shown: Bool, visible: Bool, suppressed: Bool) -> Eligibility {
        !shown ? .notShown : !visible ? .hidden : suppressed ? .still : .animate
    }

    /// Recomputes the predicate from current state and applies the transition.
    public mutating func recompute(shown: Bool, visible: Bool, suppressed: Bool, now: Date) {
        let next = Self.eligibility(shown: shown, visible: visible, suppressed: suppressed)
        let previous = eligibility
        eligibility = next
        switch next {
        case .notShown:
            epoch = nil
            burst = nil
            entryStart = nil
        case .hidden, .still:
            if epoch == nil { epoch = now }
            // A burst or entry in progress is cancelled and consumed.
            burst = nil
            entryStart = nil
        case .animate:
            if previous == .still {
                // Suppression ended while visible: the entry, with u re-seated to staticPhaseMs.
                epoch = now.addingTimeInterval(-spec.ambient.staticPhaseMs / 1000)
                entryStart = now
                burst = nil
            } else if epoch == nil {
                epoch = now
            }
            // From hidden or not shown: ambient at the current u (no replay, fade-in or entry).
        }
    }

    /// A #11 incident event for the marker (a new incident, or the first rise to a tier). It bursts only
    /// while `animate` holds; otherwise it is recorded as seen by the caller and never bursts later.
    ///
    /// The burst starts on the first ambient keyframe at least `burstLead` ahead: the renderer prepares the
    /// burst's keyframes before that instant, so no fade-in frame is skipped, and the burst starts on the
    /// ambient keyframe grid, so it meets the ambient animation with no step.
    @discardableResult
    public mutating func incidentEvent(fromTier: IncidentMarker.Tier?, now: Date) -> Bool {
        guard eligibility == .animate else { return false }
        if epoch == nil { epoch = now }
        let step = 1 / spec.ambient.fps, u = now.timeIntervalSince(epoch!)
        let u0 = ((u + Self.burstLead) / step - 1e-9).rounded(.up) * step
        burst = IncidentMarker.Burst(start: epoch!.addingTimeInterval(u0), fromTier: fromTier)
        entryStart = nil
        return true
    }

    /// The least time between an event and its burst's first frame (one ambient keyframe).
    public static let burstLead: TimeInterval = 0.1

    /// Model time at `date`, or nil while nothing is shown.
    public func u(at date: Date) -> Double? { epoch.map { date.timeIntervalSince($0) } }

    /// What the marker shows at `date` for `tier`: nil when not shown, the static frame when hidden (the
    /// explicit model values set on hide) or suppressed, else the burst, the entry or ambient.
    public func motion(at date: Date, tier: IncidentMarker.Tier?) -> IncidentMarker.Motion? {
        guard let tier, eligibility != .notShown, let epoch else { return nil }
        guard eligibility == .animate else { return .still }
        let u = date.timeIntervalSince(epoch)
        // A pending burst (age < 0) shows ambient with the layers it fades in still at opacity 0.
        if let burst, let age = burstAge(at: date) {
            return .burst(age: age, u0: burst.start.timeIntervalSince(epoch), fading: fading(burst, tier: tier))
        }
        if let entryStart {
            let age = date.timeIntervalSince(entryStart)
            if age >= 0, age < spec.timing.settleMs / 1000 { return .entry(age: age) }
        }
        return .ambient(u: u)
    }

    /// Seconds into a pending (negative) or running burst, or nil.
    public func burstAge(at date: Date) -> Double? {
        guard eligibility == .animate, let burst else { return nil }
        let age = date.timeIntervalSince(burst.start)
        return age < spec.timing.burstMs / 1000 ? age : nil
    }

    /// Layers not shown before the burst fade in; layers already shown stay fully opaque.
    public func fading(_ burst: IncidentMarker.Burst, tier: IncidentMarker.Tier) -> Set<IncidentMarker.Layer> {
        IncidentMarker.layers(tier, spec: spec).subtracting(IncidentMarker.layers(burst.fromTier, spec: spec))
    }
}
