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
    ///
    /// An event while a burst is pending or running replaces it with every shown value kept: a pending
    /// burst keeps its prepared start; a running one keeps its burst weight (the timeline is re-seated so
    /// the weight now is unchanged, and the sweep and flicker phase are u either way), the layers it was
    /// fading in keep their fade, and the layers new to this event fade in from the grid start. A rise from
    /// a tier with flames (major → critical) keeps the flames shown now and blends them to the new tier's
    /// geometry from now (`IncidentMarker.FlameRise`); a blend already under way carries over.
    @discardableResult
    public mutating func incidentEvent(fromTier: IncidentMarker.Tier?, now: Date) -> Bool {
        guard eligibility == .animate else { return false }
        if epoch == nil { epoch = now }
        let step = 1 / spec.ambient.fps, u = now.timeIntervalSince(epoch!)
        let u0 = ((u + Self.burstLead) / step - 1e-9).rounded(.up) * step
        let gridStart = epoch!.addingTimeInterval(u0)
        if let old = burst, let age = burstAge(at: now) {
            // Fade in everything either event had not shown yet (nil, nothing shown, is the lowest).
            let from = old.fromTier.flatMap { a in fromTier.map { min(a, $0) } }
            // Carry the old blend only if the outgoing tier was displaying it.
            var flamesFrom = old.flamesFrom, blendStart = old.flamesBlendStart
            let blending = if let fromTier, let flamesFrom, let blendStart {
                fromTier > flamesFrom && now.timeIntervalSince(blendStart) < spec.timing.settleMs / 1000
            } else {
                false
            }
            if !blending {
                if let fromTier, spec.layers(fromTier).flames != nil {
                    flamesFrom = fromTier
                    blendStart = now
                } else {
                    flamesFrom = nil
                    blendStart = nil
                }
            }
            if age < 0 {
                burst = IncidentMarker.Burst(start: old.start, fromTier: from, fades: old.fades,
                                             flamesFrom: flamesFrom, flamesBlendStart: blendStart)
            } else {
                let weight = IncidentMarker.Motion.burst(age: age, u0: 0, fading: []).state(spec).ambientWeight
                var fades: [IncidentMarker.Layer: Date] = [:]
                let shown = IncidentMarker.layers(fromTier, spec: spec)
                for layer in IncidentMarker.Layer.allCases {
                    fades[layer] = shown.contains(layer) ? old.fades[layer] ?? old.start : gridStart
                }
                burst = IncidentMarker.Burst(start: now.addingTimeInterval(-spec.timing.settleMs / 1000 * (1 - weight)),
                                             fromTier: from, fades: fades, flamesFrom: flamesFrom, flamesBlendStart: blendStart)
            }
        } else {
            burst = IncidentMarker.Burst(start: gridStart, fromTier: fromTier)
        }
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
            let fading = fading(burst, tier: tier)
            var offsets: [IncidentMarker.Layer: Double] = [:]
            for layer in fading {
                if let fade = burst.fades[layer], abs(fade.timeIntervalSince(burst.start)) > 1e-9 {
                    offsets[layer] = fade.timeIntervalSince(burst.start)
                }
            }
            // Only a rise blends: after a drop the lower tier's flames show at once.
            let rise = burst.flamesFrom.flatMap { from in
                burst.flamesBlendStart.map { IncidentMarker.FlameRise(from: from, offset: $0.timeIntervalSince(burst.start)) }
            }.flatMap { $0.from < tier ? $0 : nil }
            return .burst(age: age, u0: burst.start.timeIntervalSince(epoch), fading: fading, fadeOffsets: offsets, flameRise: rise)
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
