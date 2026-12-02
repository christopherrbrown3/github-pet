import CoreGraphics
import Foundation
import Testing
@testable import GitHubPetCore

private let t0 = Date(timeIntervalSinceReferenceDate: 1024)   // exact sums in tests; real dates are within 1e-7 s
private let all = Set(IncidentMarker.Layer.allCases)

/// Motions equal within date arithmetic (1e-9 s).
private func close(_ a: IncidentMarker.Motion?, _ b: IncidentMarker.Motion) -> Bool {
    switch (a, b) {
    case (.still?, .still): return true
    case (.ambient(let x, _)?, .ambient(let y, _)): return abs(x - y) < 1e-9
    case (.entry(let x)?, .entry(let y)): return abs(x - y) < 1e-9
    case (.burst(let x, let u, let f, let o, _)?, .burst(let y, let v, let g, let p, _)): return abs(x - y) < 1e-9 && abs(u - v) < 1e-9 && f == g
        && o.count == p.count && o.allSatisfy { abs($0.value - (p[$0.key] ?? .nan)) < 1e-9 }
    default: return false
    }
}

/// #179: one predicate, `animate = shown AND visible AND NOT suppressed`, gates bursts and ambient; one
/// epoch per marker; hiding and suppression cancel and consume a burst; nothing is ever replayed.
@Suite struct IncidentMarkerDriverTests {
    private func driver(shown: Bool = true, visible: Bool = true, suppressed: Bool = false, at date: Date = t0) -> IncidentMarkerDriver {
        var d = IncidentMarkerDriver()
        d.recompute(shown: shown, visible: visible, suppressed: suppressed, now: date)
        return d
    }

    @Test func predicate() {
        #expect(IncidentMarkerDriver.eligibility(shown: false, visible: true, suppressed: false) == .notShown)
        #expect(IncidentMarkerDriver.eligibility(shown: true, visible: false, suppressed: false) == .hidden)
        #expect(IncidentMarkerDriver.eligibility(shown: true, visible: false, suppressed: true) == .hidden)
        #expect(IncidentMarkerDriver.eligibility(shown: true, visible: true, suppressed: true) == .still)
        #expect(IncidentMarkerDriver.eligibility(shown: true, visible: true, suppressed: false) == .animate)
    }

    @Test func baselineActiveIncidentStartsInAmbientWithNoBurst() {
        let d = driver()
        #expect(d.burst == nil && d.entryStart == nil && d.epoch == t0)
        #expect(close(d.motion(at: t0 + 1.7, tier: .major), .ambient(u: 1.7)))
        #expect(driver(shown: false).motion(at: t0, tier: .major) == nil)
    }

    @Test func newIncidentBurstsFromTheEpochThenRunsAmbient() {
        var d = driver()
        let burst = d.incidentEvent(fromTier: nil, now: t0)
        #expect(burst)
        // The burst starts one ambient keyframe ahead (prepared first, no fade-in frame skipped).
        #expect(d.burst?.start == t0 + 0.1)
        #expect(close(d.motion(at: t0 + 0.05, tier: .critical), .burst(age: -0.05, u0: 0.1, fading: all)), "pending")
        #expect(IncidentMarker.params(tier: .critical, artSide: 128, motion: d.motion(at: t0 + 0.05, tier: .critical)!).opacity(.siren) == 0,
                "nothing shows before the fade-in")
        #expect(close(d.motion(at: t0 + 2, tier: .critical), .burst(age: 1.9, u0: 0.1, fading: all)))
        #expect(close(d.motion(at: t0 + 6.1, tier: .critical), .ambient(u: 6.1)), "the burst hands over to ambient after 6 s")
        // Unchanged polls and ticks never reset the epoch or replay.
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 9)
        #expect(close(d.motion(at: t0 + 9, tier: .critical), .ambient(u: 9)))
    }

    @Test func tierRiseBurstsAtTheCurrentModelTimeAndFadesOnlyNewLayers() {
        var d = driver()
        d.incidentEvent(fromTier: .major, now: t0 + 3.37)
        // Starts on the next ambient keyframe at least 0.1 s ahead: u0 = 3.5 (on the grid, no step).
        #expect(close(d.motion(at: t0 + 3.4, tier: .critical), .burst(age: -0.1, u0: 3.5, fading: [.smoke])))
        #expect(close(d.motion(at: t0 + 4, tier: .critical), .burst(age: 0.5, u0: 3.5, fading: [.smoke])))
        #expect(d.fading(d.burst!, tier: .critical) == [.smoke])
        #expect(d.fading(IncidentMarker.Burst(start: t0, fromTier: .minor), tier: .major) == [.flames])
    }

    @Test func eventsWhileHiddenOrSuppressedAreSeenAndNeverReplayed() {
        for (visible, suppressed) in [(false, false), (true, true), (false, true)] {
            var d = driver(visible: visible, suppressed: suppressed)
            let burst = d.incidentEvent(fromTier: nil, now: t0 + 1)
            #expect(!burst, "no burst while ineligible")
            #expect(d.burst == nil)
            d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 5)
            #expect(d.burst == nil, "becoming eligible never replays the event")
            if case .burst = d.motion(at: t0 + 5, tier: .major) { Issue.record("replayed a burst") }
        }
    }

    @Test func hideCancelsAndConsumesTheBurstAndRevealResumesAmbientAtTheCurrentU() {
        var d = driver()
        d.incidentEvent(fromTier: nil, now: t0)
        d.recompute(shown: true, visible: false, suppressed: false, now: t0 + 2)
        #expect(d.eligibility == .hidden && d.burst == nil)
        #expect(close(d.motion(at: t0 + 2, tier: .minor), .still), "hidden holds the explicit static values")
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 4)
        #expect(close(d.motion(at: t0 + 4, tier: .minor), .ambient(u: 4)), "reveal: ambient at the current u, no replay, no entry")
        #expect(d.entryStart == nil)
    }

    @Test func aWakeOrBecomeActiveAloneNeverRestartsMotion() {
        // The recompute reads current state: a wake while the panel is still occluded stays hidden.
        var d = driver(visible: false)
        d.recompute(shown: true, visible: false, suppressed: false, now: t0 + 1)
        #expect(d.eligibility == .hidden)
        #expect(close(d.motion(at: t0 + 1, tier: .major), .still))
    }

    @Test func suppressionShowsStaticAndItsEndPlaysTheEntryFromTheStaticFrame() {
        var d = driver()
        d.incidentEvent(fromTier: nil, now: t0)
        d.recompute(shown: true, visible: true, suppressed: true, now: t0 + 1)   // mid-burst
        #expect(d.eligibility == .still && d.burst == nil)
        #expect(close(d.motion(at: t0 + 1, tier: .critical), .still))
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 10)
        #expect(d.entryStart == t0 + 10)
        #expect(abs(d.u(at: t0 + 10)! - 2.3) < 1e-9, "the entry re-seats u to staticPhaseMs")
        if case .entry(let age) = d.motion(at: t0 + 10.3, tier: .critical) { #expect(abs(age - 0.3) < 1e-6) }
        else { Issue.record("expected the entry") }
        if case .ambient = d.motion(at: t0 + 10.7, tier: .critical) {} else { Issue.record("ambient after the entry") }
        // Mid-loop suppression: static at once, no burst left.
        d.recompute(shown: true, visible: true, suppressed: true, now: t0 + 20)
        #expect(close(d.motion(at: t0 + 20, tier: .critical), .still))
    }

    @Test func suppressionEndingWhileHiddenRevealsStraightIntoAmbient() {
        var d = driver(suppressed: true)
        d.recompute(shown: true, visible: false, suppressed: true, now: t0 + 1)
        d.recompute(shown: true, visible: false, suppressed: false, now: t0 + 2)
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 3)
        #expect(d.entryStart == nil)
        #expect(close(d.motion(at: t0 + 3, tier: .minor), .ambient(u: 3)))
    }

    @Test func notShownClearsEverything() {
        var d = driver()
        d.incidentEvent(fromTier: nil, now: t0)
        d.recompute(shown: false, visible: true, suppressed: false, now: t0 + 1)   // stale, failed or resolved
        #expect(d.epoch == nil && d.burst == nil && d.entryStart == nil)
        // Recovery to the same incident: silent (no event), ambient from a new epoch.
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 30)
        #expect(d.burst == nil && close(d.motion(at: t0 + 31, tier: .minor), .ambient(u: 1)))
    }

    /// A second event while a burst is pending or running replaces it with nothing shown snapping (#179
    /// review): each layer keeps its opacity, layers new to the tier start at 0, and the sweep, glow and
    /// (same tier) flames keep their values; afterwards every opacity only fades, never steps. `at` is the
    /// second event's time after a first event at t0, which starts its burst at t0 + 0.1.
    @Test(arguments: [
        (0.05, IncidentMarker.Tier?.none, IncidentMarker.Tier.major, IncidentMarker.Tier.critical),   // pending
        (0.05, .minor, .major, .major),                                                                // pending, same tier
        (0.25, nil, .major, .critical),                                                               // running, mid fade-in
        (0.45, .minor, .major, .critical),                                                            // running, ambient → burst
        (3.1, .major, .critical, .critical),                                                          // plateau, same tier
        (3.1, .minor, .major, .critical),                                                             // plateau, tier rise
        (5.8, nil, .critical, .critical),                                                             // burst → ambient
    ])
    func aSecondEventReplacesAPendingOrRunningBurstWithNoSnap(at: Double, first: IncidentMarker.Tier?,
                                                              tier1: IncidentMarker.Tier, tier2: IncidentMarker.Tier) {
        var d = driver()
        d.incidentEvent(fromTier: first, now: t0)
        let now = t0 + at, old = d.burst!
        let before = IncidentMarker.params(tier: tier1, artSide: 128, motion: d.motion(at: now, tier: tier1)!)
        d.incidentEvent(fromTier: tier1, now: now)
        let after = IncidentMarker.params(tier: tier2, artSide: 128, motion: d.motion(at: now, tier: tier2)!)
        if at < 0.1 { #expect(d.burst?.start == old.start, "a pending burst keeps its prepared start") }
        for layer in IncidentMarker.Layer.allCases {
            let was = IncidentMarker.layers(tier1).contains(layer) ? before.opacity(layer) : 0
            let shown = IncidentMarker.layers(tier2).contains(layer) ? after.opacity(layer) : 0
            #expect(abs(was - shown) < 1e-9, "\(layer) opacity \(was) → \(shown)")
        }
        #expect(abs(before.beaconAlpha - after.beaconAlpha) < 1e-9 && abs(before.beaconAngle - after.beaconAngle) < 1e-9)
        #expect(abs(before.glowAlpha - after.glowAlpha) < 1e-9 && abs(before.lampAlpha - after.lampAlpha) < 1e-9)
        if tier1 == tier2 {
            let diff = zip(before.flames, after.flames).flatMap { zip($0, $1).map { abs($0.height - $1.height) + abs($0.lean - $1.lean) } }
            #expect((diff.max() ?? 0) < 1e-9, "flames keep their burst weight and phase")
        }
        // Then at 60 samples/s through the rest of the burst and the handoff: opacities only rise, never by
        // more than a lone burst's steepest fade-in frame, and the burst runs at least burstMs - settleMs
        // from the event.
        let fade = (0...30).map { IncidentMarker.Motion.burst(age: Double($0) / 60, u0: 0, fading: all).state().envelope }
        let steepest = zip(fade, fade.dropFirst()).map { $1 - $0 }.max()!
        var last = after
        for i in 1...(8 * 60) {
            let m = IncidentMarker.params(tier: tier2, artSide: 128, motion: d.motion(at: now + Double(i) / 60, tier: tier2)!)
            for layer in IncidentMarker.layers(tier2) {
                let step = m.opacity(layer) - last.opacity(layer)
                #expect(step > -1e-9 && step < steepest + 1e-9, "\(layer) steps \(step) at \(Double(i) / 60) s")
            }
            #expect(abs(m.beaconAlpha - last.beaconAlpha) < 0.05)
            last = m
        }
        #expect(d.burstAge(at: now + 5.39) != nil)
        #expect(IncidentMarker.layers(tier2).allSatisfy { last.opacity($0) == 1 })
    }

    private func flameJump(_ a: IncidentMarker.Params, _ b: IncidentMarker.Params) -> Double {
        zip(a.flames, b.flames).flatMap { zip($0, $1).map {
            max(abs($0.height - $1.height), abs($0.lean - $1.lean), abs($0.halfWidth - $1.halfWidth)) } }.max() ?? .infinity
    }

    /// Major → critical while a major burst is pending or running (#179 review): the flames shown at the
    /// event are major's, held, then crossfade into critical's live flames over settleMs with the motion's own
    /// opacity; a further event for the same tier leaves the blend alone.
    @Test(arguments: [0.05, 0.25, 3.1, 5.8])
    func anInterruptedTierRiseBlendsTheFlamesFromWhatWasShown(at: Double) {
        var d = driver()
        d.setTier(.major, now: t0)
        d.incidentEvent(fromTier: nil, now: t0)
        let now = t0 + at, settle = IncidentMarkerSpec.standard.timing.settleMs / 1000
        for side in [64.0, 128, 256] {
            let before = IncidentMarker.params(tier: .major, artSide: side, motion: d.motion(at: now, tier: .major)!)
            var e = d
            e.setTier(.critical, now: now)
            e.incidentEvent(fromTier: .major, now: now)
            #expect(e.flameChange == .init(fromTier: .major, fromMotion: d.motion(at: now, tier: .major)!, start: now))
            let after = IncidentMarker.params(tier: .critical, artSide: side, motion: e.motion(at: now, tier: .critical)!)
            #expect(flameJump(before, after) < 1e-9, "major's geometry at the event, \(side)")
            #expect(abs(before.opacity(.flames) - after.opacity(.flames)) < 1e-9)
            // In between: the held major shape and critical's live flames, weighted by the elapsed blend.
            for t in stride(from: 0.0, through: 0.9, by: 0.05) {
                let motion = e.motion(at: now + t, tier: .critical)!, w = min(1, t / settle)
                let plain: IncidentMarker.Motion
                switch motion {
                case .burst(let age, let u0, let fading, let offsets, _):
                    plain = .burst(age: age, u0: u0, fading: fading, fadeOffsets: offsets)
                case .ambient(let u, _):
                    // Past the burst's end: ambient as keyframed, the burst's ambient term.
                    plain = .burst(age: 6, u0: u - 6, fading: [])
                default: continue
                }
                let critical = IncidentMarker.params(tier: .critical, artSide: side, motion: plain)
                let wanted = IncidentMarker.Params.lerp(before, critical, w)
                let shown = IncidentMarker.params(tier: .critical, artSide: side, motion: motion)
                #expect(flameJump(shown, wanted) < 1e-9, "blend \(w) at \(t) s, \(side)")
                if case .burst = motion { #expect(shown.opacities == critical.opacities) }
            }
            var f = e
            f.setTier(.critical, now: now + 0.2)
            f.incidentEvent(fromTier: .critical, now: now + 0.2)
            #expect(f.flameChange == e.flameChange)
        }
    }

    /// PM (dev-179): a critical → major drop and a re-escalation blend the flames, visually only, from exactly
    /// what shows to the new tier over settleMs. The tier applies at once (no smoke held), no burst starts,
    /// and a re-escalation mid-blend starts from the blend's current shape.
    @Test(arguments: [0.05, 1.28, 5.7, 9.0])
    func aDropAndAReEscalationBlendFromTheShownFlames(at: Double) {
        let settle = IncidentMarkerSpec.standard.timing.settleMs / 1000
        var d = driver()
        d.setTier(.critical, now: t0)
        d.incidentEvent(fromTier: nil, now: t0)
        let drop = t0 + at, burst = d.burst
        for side in [64.0, 128, 256] {
            var e = d
            let before = IncidentMarker.params(tier: .critical, artSide: side, motion: e.motion(at: drop, tier: .critical)!)
            e.setTier(.major, now: drop)
            #expect(e.burst == burst, "a drop starts no burst")
            let after = IncidentMarker.params(tier: .major, artSide: side, motion: e.motion(at: drop, tier: .major)!)
            #expect(flameJump(before, after) < 1e-9, "critical's flames at the drop, \(side)")
            #expect(after.puffs.isEmpty, "the drop removes the smoke at once")
            // At its end the blend is major's flames as keyframed (the burst's, or ambient on the 0.1 s grid).
            let blend = e.motion(at: drop, tier: .major)!.flameBlend!
            let (withBlend, plain): (IncidentMarker.Motion, IncidentMarker.Motion) = switch e.motion(at: drop + settle, tier: .major)! {
            case .burst(let a, let u0, let f, let o, _): (.burst(age: a, u0: u0, fading: f, fadeOffsets: o, flames: blend),
                                                           .burst(age: a, u0: u0, fading: f, fadeOffsets: o))
            case .ambient(let u, _): (.ambient(u: u, flames: blend), .burst(age: 6, u0: u - 6, fading: []))
            default: (.still, .still)
            }
            #expect(e.motion(at: drop + settle + 1e-6, tier: .major)!.flameBlend == nil)
            #expect(flameJump(IncidentMarker.params(tier: .major, artSide: side, motion: withBlend),
                              IncidentMarker.params(tier: .major, artSide: side, motion: plain)) < 1e-9, "major's flames after the blend")
            // Re-escalation mid-blend (an event, or silent): from the current shape, not major's.
            for event in [true, false] {
                var r = e
                let rerise = drop + 0.3
                let shown = IncidentMarker.params(tier: .major, artSide: side, motion: r.motion(at: rerise, tier: .major)!)
                r.setTier(.critical, now: rerise)
                if event { r.incidentEvent(fromTier: .major, now: rerise) }
                #expect(r.flameChange?.fromTier == .major && r.flameChange?.fromMotion.flameBlend != nil, "the drop's blend, held where it was")
                let resumed = IncidentMarker.params(tier: .critical, artSide: side, motion: r.motion(at: rerise, tier: .critical)!)
                #expect(flameJump(shown, resumed) < 1e-9, "mid-blend geometry at re-escalation, \(side), event \(event)")
                let mid = IncidentMarker.params(tier: .critical, artSide: side, motion: r.motion(at: rerise + settle / 2, tier: .critical)!)
                let width = { (p: IncidentMarker.Params) in p.flames[0][0].halfWidth }
                let critical = IncidentMarker.params(tier: .critical, artSide: side, motion: .ambient(u: 0))
                #expect(width(mid) > width(shown) + 1e-6 && width(mid) < width(critical) - 1e-6)
            }
        }
    }

    /// Without motion a tier change shows the new tier at once; a silent rise from steady ambient too, and a
    /// drop to a tier without flames removes them at once.
    @Test func aTierChangeBlendsOnlyWhileAnimating() {
        for suppressed in [true, false] {
            var d = driver(suppressed: suppressed)
            d.setTier(.critical, now: t0)
            d.setTier(.major, now: t0 + 1)
            #expect((d.flameChange != nil) == !suppressed)
            d.setTier(.minor, now: t0 + 1.1)
            #expect(d.flameChange == nil)
        }
        var d = driver()
        d.setTier(.major, now: t0)
        d.setTier(.critical, now: t0 + 1)
        #expect(d.flameChange == nil)
        d.setTier(.major, now: t0 + 2)
        #expect(d.flameChange != nil)
        d.recompute(shown: true, visible: false, suppressed: false, now: t0 + 2.1)
        #expect(d.flameChange == nil, "hiding consumes the blend")
        if case .still = d.motion(at: t0 + 2.2, tier: .major) {} else { Issue.record("hidden shows the still frame") }
    }

    /// The blend's flames stay inside the keep-out at every size: between a held shape and the live flames.
    @Test func aFlameBlendStaysInsideTheKeepOut() {
        let spec = IncidentMarkerSpec.standard, band = spec.keepOut.topBandMaxY
        for side in [64.0, 128, 256] {
            let nested = IncidentMarker.FlameBlend(fromTier: .critical, fromMotion: .burst(age: 1, u0: 2, fading: []), startU: 2.8)
            for (tier, fromTier, fromMotion) in [(IncidentMarker.Tier.critical, IncidentMarker.Tier.major, IncidentMarker.Motion.ambient(u: 2.95)),
                                                 (.major, .critical, .burst(age: 0.9, u0: 2.1, fading: [.smoke])),
                                                 (.critical, .major, .burst(age: 1.2, u0: 2, fading: [], flames: nested))] {
                for offset in [-0.05, 0.0, 0.25, 3.1, 5.8] {
                    let blend = IncidentMarker.FlameBlend(fromTier: fromTier, fromMotion: fromMotion, startU: 3.37 + offset)
                    for i in -6...(Int(6.8 * 60)) {
                        let m = IncidentMarker.params(tier: tier, artSide: side,
                                                      motion: .burst(age: Double(i) / 60, u0: 3.37, fading: [.smoke], flames: blend))
                        #expect(IncidentMarker.topmostY(tier: tier, artSide: side, params: m) >= band)
                        for f in m.flames.first ?? [] { #expect(spec.flames.baseY - f.height >= spec.flames.maxTip.criticalMinY) }
                        let a = IncidentMarker.params(tier: tier, artSide: side, motion: .ambient(u: 3.37 + Double(i) / 60, flames: blend))
                        #expect(IncidentMarker.topmostY(tier: tier, artSide: side, params: a) >= band)
                    }
                }
            }
        }
    }

    @Test func aBurstDuringTheEntryStartsAtOnce() {
        var d = driver(suppressed: true)
        d.recompute(shown: true, visible: true, suppressed: false, now: t0 + 5)
        d.incidentEvent(fromTier: .major, now: t0 + 5.2)
        #expect(d.entryStart == nil)
        if case .burst(_, let u0, _, _, _) = d.motion(at: t0 + 5.3, tier: .critical) { #expect(abs(u0 - 2.6) < 1e-9) }
        else { Issue.record("expected the burst") }
    }
}

/// #179: the shared model's joins, loop and keep-out (incident-marker.md, Joining, Renderer timing).
@Suite struct IncidentMarkerModelTests {
    private let spec = IncidentMarkerSpec.standard
    private static let tiers: [IncidentMarker.Tier] = [.minor, .major, .critical]

    private func flameDiff(_ a: IncidentMarker.Params, _ b: IncidentMarker.Params) -> Double {
        zip(a.flames, b.flames).flatMap { zip($0, $1).map { max(abs($0.height - $1.height), abs($0.lean - $1.lean)) } }.max() ?? 0
    }

    private func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = (a - b).truncatingRemainder(dividingBy: 360)
        return min(abs(d), 360 - abs(d))
    }

    /// Ambient as Core Animation shows it: linear between the 0.1 s grid keyframes.
    private func ambientOnGrid(_ tier: IncidentMarker.Tier, _ side: Double, u: Double) -> IncidentMarker.Params {
        let step = 1 / spec.ambient.fps, k = (u / step + 1e-9).rounded(.down), f = u / step - k
        return IncidentMarker.Params.lerp(IncidentMarker.params(tier: tier, artSide: side, motion: .ambient(u: k * step)),
                                          IncidentMarker.params(tier: tier, artSide: side, motion: .ambient(u: (k + 1) * step)), f)
    }

    @Test func newIncidentBurstEndsExactlyOnAmbient() {
        for tier in Self.tiers {
            for side in [64.0, 128, 256] {
                let end = IncidentMarker.params(tier: tier, artSide: side, motion: .burst(age: 6, u0: 0, fading: all))
                let ambient = IncidentMarker.params(tier: tier, artSide: side, motion: .ambient(u: 6))
                #expect(flameDiff(end, ambient) < 1e-9)
                #expect(abs(end.beaconAlpha - ambient.beaconAlpha) < 1e-9)
                #expect(angleDiff(end.beaconAngle, ambient.beaconAngle) < 1e-9)
                #expect(abs(end.glowRadius - ambient.glowRadius) < 1e-9 && abs(end.lampAlpha - ambient.lampAlpha) < 1e-9)
            }
        }
    }

    /// The nonzero-phase tier-rise seam: a burst at an off-grid u0 starts and ends on ambient as Core
    /// Animation interpolates it (the 0.1 s keyframe grid), not on the exact ambient formula, which differs
    /// by up to ~0.7 canvas units between keyframes.
    @Test(arguments: [3.37, 0.05, 13.3333, 7.91])
    func tierRiseBurstMeetsTheKeyframedAmbientWithNoStep(u0: Double) {
        for side in [64.0, 128, 256] {
            for tier in [IncidentMarker.Tier.major, .critical] {
                let start = IncidentMarker.params(tier: tier, artSide: side, motion: .burst(age: 0, u0: u0, fading: [.smoke]))
                let end = IncidentMarker.params(tier: tier, artSide: side, motion: .burst(age: 6, u0: u0, fading: [.smoke]))
                #expect(flameDiff(start, ambientOnGrid(tier, side, u: u0)) < 1e-9, "start \(tier) \(side) u0 \(u0)")
                #expect(flameDiff(end, ambientOnGrid(tier, side, u: u0 + 6)) < 1e-9, "end \(tier) \(side) u0 \(u0)")
            }
        }
        // The exact formula is not what the screen shows between keyframes: the old seam was real.
        let exact = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: 9.37))
        #expect(flameDiff(exact, ambientOnGrid(.critical, 256, u: 9.37)) > 0.1)
    }

    @Test func entryStartsOnTheStaticFrame() {
        for tier in Self.tiers {
            for side in [64.0, 128, 256] {
                let entry = IncidentMarker.params(tier: tier, artSide: side, motion: .entry(age: 0))
                let still = IncidentMarker.params(tier: tier, artSide: side, motion: .still)
                #expect(angleDiff(entry.beaconAngle, still.beaconAngle) < 1e-9, "u = 2.3 s points the sweep at -105°")
                #expect(entry.beaconAlpha == still.beaconAlpha && entry.glowAlpha == still.glowAlpha)
                #expect(entry.glowRadius == still.glowRadius && entry.lampAlpha == still.lampAlpha)
                #expect(flameDiff(entry, still) < 1e-9)
                #expect(zip(entry.puffs, still.puffs).allSatisfy { abs($0.alpha - $1.alpha) < 1e-9 })
            }
        }
    }

    @Test func ambientLoopsEveryTwoPointFourSeconds() {
        for tier in Self.tiers {
            for u in stride(from: 0.0, to: 2.4, by: 0.05) {
                let a = IncidentMarker.params(tier: tier, artSide: 128, motion: .ambient(u: u))
                let b = IncidentMarker.params(tier: tier, artSide: 128, motion: .ambient(u: u + 2.4))
                #expect(flameDiff(a, b) < 1e-9 && angleDiff(a.beaconAngle, b.beaconAngle) < 1e-9)
                #expect(zip(a.puffs, b.puffs).allSatisfy { abs($0.cy - $1.cy) < 1e-6 && abs($0.alpha - $1.alpha) < 1e-6 })
            }
        }
    }

    @Test func staticFrameValues() {
        let still = IncidentMarker.params(tier: .critical, artSide: 256, motion: .still)
        #expect(still.beaconAngle == -105 && still.beaconAlpha == 0.34)
        #expect(still.glowAlpha == 0.6 && still.glowRadius == 34 && still.lampAlpha == 0)
        #expect(still.puffs.suffix(4).allSatisfy { $0.alpha == 0.8 } && still.puffs.dropLast(4).allSatisfy { $0.alpha == 0 })
    }

    /// Keep-out over the full motion at 60 samples/s and every keyframe midpoint: the burst (new incident
    /// and an off-grid tier rise), the entry and an ambient loop, at every size and tier.
    @Test func keepOutAndTipBoundsHoldThroughEveryMode() {
        let band = spec.keepOut.topBandMaxY
        for side in [64.0, 128, 256] {
            for tier in Self.tiers {
                var motions: [IncidentMarker.Motion] = [.still]
                for i in 0...Int(8.4 * 60) {
                    let t = Double(i) / 60
                    motions.append(t < 6 ? .burst(age: t, u0: 0, fading: all) : .ambient(u: t))
                    motions.append(t < 6 ? .burst(age: t, u0: 3.37, fading: [.smoke]) : .ambient(u: 3.37 + t))
                    motions.append(t < 0.6 ? .entry(age: t) : .ambient(u: 2.3 + t))
                }
                // Halfway between 30 fps burst keyframes (linear interpolation of every value).
                let keys = (0...180).map { IncidentMarker.params(tier: tier, artSide: side, motion: .burst(age: Double($0) / 30, u0: 0, fading: all)) }
                let mids = zip(keys, keys.dropFirst()).map { IncidentMarker.Params.lerp($0, $1, 0.5) }
                var topFlame = 256.0, top = 256.0, topPuff = 256.0
                for m in motions.map({ IncidentMarker.params(tier: tier, artSide: side, motion: $0) }) + mids {
                    top = min(top, IncidentMarker.topmostY(tier: tier, artSide: side, params: m))
                    for f in m.flames.first ?? [] { topFlame = min(topFlame, spec.flames.baseY - f.height) }
                    for p in m.puffs where p.alpha > 0 { topPuff = min(topPuff, p.cy - p.r) }
                }
                #expect(top >= band, "\(tier) at \(side): topmost y \(top)")
                if tier == .major { #expect(topFlame >= spec.flames.maxTip.majorMinY, "major tip \(topFlame) at \(side)") }
                if tier == .critical { #expect(topFlame >= spec.flames.maxTip.criticalMinY, "critical tip \(topFlame) at \(side)") }
                #expect(topPuff >= 70, "smoke top \(topPuff) at \(side)")
            }
        }
    }

    @Test func ambientPeakFlameEqualsTheBurstPeak() {
        let a = spec.ambient.flames, b = spec.flames.flicker
        let ambientPeak = a.heightBase + a.heightAmp * (a.waveOffset + a.waves.map(\.amp).reduce(0, +))
        let burstPeak = b.heightBase + b.heightAmp * (b.waveOffset + b.waves.map(\.amp).reduce(0, +))
        #expect(abs(ambientPeak - 1) < 1e-9 && abs(burstPeak - 1) < 1e-9)
    }

    @Test func everyAmbientPeriodDividesTheLoop() {
        let loop = spec.ambient.loopMs / 1000
        let periods = [spec.ambient.beaconSweep.periodMs / 1000, spec.ambient.flames.leanPeriodS, spec.smoke.lifeMs / 1000,
                       spec.smoke.staggerMs / 1000, spec.flames.flicker.leanPeriodS, spec.beaconSweep.periodMs / 1000]
            + spec.ambient.flames.waves.map(\.periodS) + spec.flames.flicker.waves.map(\.periodS)
        for p in periods { #expect(abs((loop / p).rounded() - loop / p) < 1e-9, "\(p) s") }
        #expect(abs((spec.ambient.staticPhaseMs / 1000 * spec.ambient.fps).rounded() - spec.ambient.staticPhaseMs / 1000 * spec.ambient.fps) < 1e-9)
    }

    @Test func flamePathTopologyIsFixed() {
        // Every keyframe path has the same elements in the same order: per tongue move, 2 curves, close.
        func elements(_ m: IncidentMarker.Params) -> [CGPathElementType] {
            var types: [CGPathElementType] = []
            IncidentMarker.flamePath(tier: .critical, artSide: 128, layer: spec.flames.nestedScales[0], shapes: m.flames[0])
                .applyWithBlock { types.append($0.pointee.type) }
            return types
        }
        let reference = elements(IncidentMarker.params(tier: .critical, artSide: 128, motion: .still))
        #expect(reference.count == 6 * 4)
        for u in stride(from: 0.0, to: 2.4, by: 0.1) {
            #expect(elements(IncidentMarker.params(tier: .critical, artSide: 128, motion: .ambient(u: u))) == reference)
        }
    }
}
