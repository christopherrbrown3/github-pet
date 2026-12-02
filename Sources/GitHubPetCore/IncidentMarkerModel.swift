import CoreGraphics
import Foundation

/// The shared marker model (#179): every drawn value at model time `u`, for the burst, the entry, ambient
/// and the static frame. Transcribed from `params` in docs/design/incidents/render-incident-preview.swift.
/// The live Core Animation tree is keyframed from it, and fixed-date snapshots draw it directly.
extension IncidentMarker {
    /// The marker's state at an instant. `u` is model time in seconds since the marker epoch (ambient.clock).
    public indirect enum Motion: Equatable, Sendable {
        /// The static frame (Reduce Motion, quiet hours, snooze).
        case still
        /// Ambient at model time u; `flames` is a flame blend after a tier change, while it runs.
        case ambient(u: Double, flames: FlameBlend? = nil)
        /// A burst `age` s after it started at model time u0, fading in `fading`; past burstMs it is ambient.
        /// Before it starts (age < 0) it is ambient with the fading layers at opacity 0. A fading layer in
        /// `fadeOffsets` starts its fade that many seconds after the burst (before it, if negative): a
        /// burst that replaced a running one keeps each layer's fade where it was. `flames` is a flame blend
        /// after a tier change: the flames keep the geometry shown at the change.
        case burst(age: Double, u0: Double, fading: Set<Layer>, fadeOffsets: [Layer: Double] = [:], flames: FlameBlend? = nil)
        /// The static frame easing into ambient, `age` s after suppression ended; the epoch is re-seated so
        /// u = staticPhaseMs + age. Past settleMs it is ambient.
        case entry(age: Double)

        /// Model time, the burst-vs-ambient weight (1 = ambient), the static weight (1 = static frame) and
        /// the fade-in envelope.
        public func state(_ spec: IncidentMarkerSpec = .standard)
            -> (u: Double, ambientWeight: Double, staticWeight: Double, envelope: Double) {
            let burst = spec.timing.burstMs / 1000, settle = spec.timing.settleMs / 1000, fadeIn = spec.timing.fadeInMs / 1000
            switch self {
            case .still: return (spec.ambient.staticPhaseMs / 1000, 1, 1, 1)
            case .ambient(let u, _): return (u, 1, 0, 1)
            case .burst(let age, let u0, _, _, _):
                let a = min(max(age, 0), burst)
                // Ambient -> burst over the first settleMs, burst -> ambient over the last settleMs.
                let w = a < settle ? 1 - a / settle : max(0, (a - (burst - settle)) / settle)
                let envelope = age < fadeIn ? IncidentMarker.ease(max(age, 0) / fadeIn, spec.timing.fadeInCurve) : 1
                return (u0 + age, w, 0, envelope)
            case .entry(let age):
                return (spec.ambient.staticPhaseMs / 1000 + age, 1, max(0, 1 - age / settle), 1)
            }
        }

        public var fading: Set<Layer> {
            if case .burst(_, _, let fading, _, _) = self { return fading }
            return []
        }

        /// Each fading layer's fade-in envelope: its own fade age through the fade-in curve.
        public func opacities(_ spec: IncidentMarkerSpec = .standard) -> [Layer: Double] {
            guard case .burst(let age, _, let fading, let offsets, _) = self else { return [:] }
            let fadeIn = spec.timing.fadeInMs / 1000
            return Dictionary(uniqueKeysWithValues: fading.map { layer in
                let a = age - (offsets[layer] ?? 0)
                return (layer, a < fadeIn ? IncidentMarker.ease(max(a, 0) / fadeIn, spec.timing.fadeInCurve) : 1)
            })
        }

        public var flameBlend: FlameBlend? {
            switch self {
            case .ambient(_, let blend), .burst(_, _, _, _, let blend): blend
            default: nil
            }
        }

        /// How far the flames are from the blend's start geometry to the shown tier's (1 = the shown tier's).
        public func flameBlendWeight(_ spec: IncidentMarkerSpec = .standard) -> Double {
            guard let blend = flameBlend else { return 1 }
            return min(1, max(0, (state(spec).u - blend.startU) / (spec.timing.settleMs / 1000)))
        }
    }

    /// A flame tier change while the marker animates (dev-179): a drop (critical → major), or a rise while a
    /// burst is pending or running or a blend is still under way. The flames shown at the change were
    /// `fromTier`'s at `fromMotion` (which may itself be a blend caught part way); that one shape, held,
    /// crossfades linearly (each tongue's height, lean and width) into the shown tier's live flames over
    /// settleMs from model time `startU`. Visual only: the tier and its layers apply at the change. The held
    /// shape does not flicker, so a tongue tip moves steadily from where it was to the new tier's motion
    /// and does not dither across the cells in between (≤ 2 flashes/s per 8 pt cell, PM dev-179).
    public struct FlameBlend: Equatable, Sendable {
        public var fromTier: Tier
        public var fromMotion: Motion
        public var startU: Double
        public init(fromTier: Tier, fromMotion: Motion, startU: Double) {
            self.fromTier = fromTier
            self.fromMotion = fromMotion
            self.startU = startU
        }
    }

    public struct Puff: Equatable, Sendable { public var cx, cy, r, alpha: Double }
    /// One tongue: its height and lean, and its half width (all scaled by the nested layer).
    public struct FlameShape: Equatable, Sendable { public var height, lean, halfWidth: Double }

    /// Everything a renderer needs. Flame values are per nested layer, then per tongue, already scaled by
    /// the layer. Puffs list the moving stream first, then the four static puffs; unused ones have alpha 0.
    public struct Params: Equatable, Sendable {
        public var beaconAngle, beaconAlpha: Double
        public var glowAlpha, glowRadius, lampAlpha: Double
        public var flames: [[FlameShape]]
        public var puffs: [Puff]
        public var envelope: Double
        public var fading: Set<Layer>
        /// Each fading layer's own envelope (a replacing burst keeps the fades it carried); `envelope`
        /// stands in for a layer missing here.
        public var opacities: [Layer: Double] = [:]

        public func opacity(_ layer: Layer) -> Double { fading.contains(layer) ? opacities[layer] ?? envelope : 1 }

        /// Linear interpolation of every value: what Core Animation does between two keyframes.
        public static func lerp(_ a: Params, _ b: Params, _ t: Double) -> Params {
            func l(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
            return Params(
                beaconAngle: l(a.beaconAngle, b.beaconAngle), beaconAlpha: l(a.beaconAlpha, b.beaconAlpha),
                glowAlpha: l(a.glowAlpha, b.glowAlpha), glowRadius: l(a.glowRadius, b.glowRadius), lampAlpha: l(a.lampAlpha, b.lampAlpha),
                flames: zip(a.flames, b.flames).map { zip($0, $1).map { FlameShape(height: l($0.height, $1.height), lean: l($0.lean, $1.lean),
                                                                             halfWidth: l($0.halfWidth, $1.halfWidth)) } },
                puffs: zip(a.puffs, b.puffs).map { Puff(cx: l($0.cx, $1.cx), cy: l($0.cy, $1.cy), r: l($0.r, $1.r), alpha: l($0.alpha, $1.alpha)) },
                envelope: l(a.envelope, b.envelope), fading: a.fading,
                opacities: a.opacities.reduce(into: [:]) { $0[$1.key] = l($1.value, b.opacities[$1.key] ?? $1.value) })
        }
    }

    /// The sweep angle at model time u, the same in burst, entry and ambient, so it never jumps.
    public static func ambientAngle(_ u: Double, spec: IncidentMarkerSpec = .standard) -> Double {
        spec.ambient.beaconSweep.startAngleDeg + 360 * u / (spec.ambient.beaconSweep.periodMs / 1000)
    }

    /// The nested flame layers drawn at this art size (64 pt keeps outer and core only).
    public static func flameLayers(artSide: Double, spec: IncidentMarkerSpec = .standard) -> [IncidentMarkerSpec.Flames.Nested] {
        let allowed = spec.sizeOverride(artSide: artSide)?.nestedScaleTokens
        return spec.flames.nestedScales.filter { allowed?.contains($0.token) ?? true }
    }

    /// One flicker formula (flames.flicker for the burst, ambient.flames between bursts).
    static func flicker(_ t: IncidentMarkerSpec.Tongue, time: Double, set f: IncidentMarkerSpec.Flames.Flicker,
                        lag: Double = 0, leanUnits: Double? = nil) -> FlameShape {
        let phase = t.phase + lag
        var wave = f.waveOffset
        for w in f.waves { wave += w.amp * sin(2 * .pi * (time / w.periodS + w.phaseMul * phase)) }
        return FlameShape(height: t.height * (f.heightBase + f.heightAmp * wave),
                          lean: (leanUnits ?? f.leanUnits) * sin(2 * .pi * (time / f.leanPeriodS + phase)), halfWidth: t.halfWidth)
    }

    /// Ambient flames (unscaled by the nested layer) at u.
    static func ambientFlame(_ t: IncidentMarkerSpec.Tongue, u: Double, lag: Double, lean: Double,
                             spec: IncidentMarkerSpec) -> FlameShape {
        flicker(t, time: u, set: spec.ambient.flames.flicker, lag: lag, leanUnits: lean)
    }

    /// Ambient flames as Core Animation shows them: linear between the ambient keyframes, which sit on the
    /// fixed grid of u at multiples of 1/ambient.fps. The burst blends from and to these values, so a burst
    /// that starts or ends off the grid (a tier rise at any u) meets the ambient animation with no step.
    static func ambientFlameOnGrid(_ t: IncidentMarkerSpec.Tongue, u: Double, lag: Double, lean: Double,
                                   spec: IncidentMarkerSpec) -> FlameShape {
        let step = 1 / spec.ambient.fps
        let k = (u / step + 1e-9).rounded(.down), f = u / step - k
        let a = ambientFlame(t, u: k * step, lag: lag, lean: lean, spec: spec)
        guard f > 1e-9 else { return a }
        let b = ambientFlame(t, u: (k + 1) * step, lag: lag, lean: lean, spec: spec)
        return FlameShape(height: a.height + (b.height - a.height) * f, lean: a.lean + (b.lean - a.lean) * f, halfWidth: a.halfWidth)
    }

    /// One stream puff at `age` (0...1 of its life), before the static weight.
    public static func streamPuff(_ e: IncidentMarkerSpec.Smoke.Emitter, age: Double, artSide: Double,
                                  spec: IncidentMarkerSpec = .standard) -> Puff {
        let smoke = spec.smoke
        let minR = spec.sizeOverride(artSide: artSide)?.smokeMinRadius ?? 0
        let p = ease(age, smoke.curve.motion)
        let alphaIn = spec.ambient.smoke.alphaInFraction
        let ramp = alphaIn > 0 ? min(1, age / alphaIn) : 1
        return Puff(cx: e.x + e.dx * p, cy: e.y + e.dy * p,
                    r: max(minR, smoke.radius[0] + (smoke.radius[1] - smoke.radius[0]) * p),
                    alpha: (smoke.alphaScale[0] + (smoke.alphaScale[1] - smoke.alphaScale[0]) * age) * ramp)
    }

    /// Each stream puff's emitter and time offset (s): emitter.phase × stagger + k × stagger.
    public static func streamPuffs(artSide: Double, spec: IncidentMarkerSpec = .standard)
        -> [(emitter: IncidentMarkerSpec.Smoke.Emitter, offset: Double)] {
        let smoke = spec.smoke, stagger = smoke.staggerMs / 1000
        let count = spec.sizeOverride(artSide: artSide)?.smokeCountPerEmitter ?? smoke.countPerEmitter
        return smoke.emitters.flatMap { e in (0..<count).map { k in (e, e.phase * stagger + Double(k) * stagger) } }
    }

    /// The shared model: the marker's drawn values for one tier at one instant.
    public static func params(tier: Tier, artSide: Double, motion: Motion, spec: IncidentMarkerSpec = .standard) -> Params {
        let s = motion.state(spec)
        let wb = s.ambientWeight, ws = s.staticWeight
        let still = motion == .still
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

        let angle = still ? spec.static.beaconAngleDeg : ambientAngle(s.u, spec: spec)
        let beaconAlpha = lerp(lerp(spec.beaconSweep.alpha, spec.ambient.beaconSweep.alpha, wb), spec.static.beaconAlpha, ws)

        let pulseSpec = spec.ambient.siren, glow = spec.siren.glow
        let pulse = 0.5 + 0.5 * cos((angle - pulseSpec.peakAngleDeg) * .pi / 180)
        let glowAlpha = lerp(lerp(pulseSpec.glowAlpha[0], pulseSpec.glowAlpha[1], pulse), glow.alpha, ws)
        let glowRadius = lerp(lerp(pulseSpec.glowRadius[0], pulseSpec.glowRadius[1], pulse), glow.radius, ws)
        let lampAlpha = lerp(lerp(pulseSpec.lamp.alpha[0], pulseSpec.lamp.alpha[1], pulse), 0, ws)

        var flames: [[FlameShape]] = []
        let tongues = spec.tongues(tier, artSide: artSide)
        if !tongues.isEmpty {
            let lean = spec.ambientLeanUnits(artSide: artSide)
            // Core Animation shows ambient flames linearly between keyframes: the burst and a blend join it there.
            let onGrid: Bool = { if case .burst = motion { return true }; return motion.flameBlend != nil }()
            for layer in flameLayers(artSide: artSide, spec: spec) {
                let lag = spec.ambient.flames.nestedPhaseLag[layer.token] ?? 0
                flames.append(tongues.map { t in
                    let b = flicker(t, time: s.u, set: spec.flames.flicker)
                    let a = onGrid ? ambientFlameOnGrid(t, u: s.u, lag: lag, lean: lean, spec: spec)
                                     : ambientFlame(t, u: s.u, lag: lag, lean: lean, spec: spec)
                    let h = lerp(lerp(b.height, a.height, wb), t.height * spec.static.flameHeightFactor, ws)
                    let leanNow = lerp(lerp(b.lean, a.lean, wb), spec.static.flameLean, ws)
                    return FlameShape(height: h * layer.height, lean: leanNow * layer.height, halfWidth: t.halfWidth * layer.width)
                })
            }
            if let blend = motion.flameBlend, case let w = motion.flameBlendWeight(spec), w < 1 {
                let held = params(tier: blend.fromTier, artSide: artSide, motion: blend.fromMotion, spec: spec).flames
                if held.map(\.count) == flames.map(\.count) {
                    flames = zip(held, flames).map { zip($0, $1).map { a, b in
                        FlameShape(height: lerp(a.height, b.height, w), lean: lerp(a.lean, b.lean, w), halfWidth: lerp(a.halfWidth, b.halfWidth, w))
                    } }
                }
            }
        }

        var puffs: [Puff] = []
        if spec.layers(tier).smoke {
            let life = spec.smoke.lifeMs / 1000
            let minR = spec.sizeOverride(artSide: artSide)?.smokeMinRadius ?? 0
            for (e, offset) in streamPuffs(artSide: artSide, spec: spec) {
                var ageS = (s.u + offset).truncatingRemainder(dividingBy: life)
                if ageS < 0 { ageS += life }
                var puff = streamPuff(e, age: ageS / life, artSide: artSide, spec: spec)
                puff.alpha *= 1 - ws
                puffs.append(puff)
            }
            for p in spec.smoke.static {
                puffs.append(Puff(cx: p.cx, cy: p.cy, r: max(minR, p.r), alpha: spec.static.smokeAlphaScale * ws))
            }
        }
        return Params(beaconAngle: angle, beaconAlpha: beaconAlpha, glowAlpha: glowAlpha, glowRadius: glowRadius,
                      lampAlpha: lampAlpha, flames: flames, puffs: puffs, envelope: s.envelope, fading: motion.fading,
                      opacities: motion.opacities(spec))
    }

    /// The flame path for one nested layer, with one topology for every keyframe: per tongue one move, two
    /// cubics and a close, left base → tip → right base. Core Animation interpolates it point by point.
    public static func flamePath(tier: Tier, artSide: Double, layer: IncidentMarkerSpec.Flames.Nested,
                                 shapes: [FlameShape], spec: IncidentMarkerSpec = .standard) -> CGPath {
        let flames = spec.flames, baseY = flames.baseY
        let (c1, c2, tipLean) = (flames.shape.leftControl1, flames.shape.leftControl2, flames.shape.tipLeanFactor)
        let path = CGMutablePath()
        for (t, f) in zip(spec.tongues(tier, artSide: artSide), shapes) {
            let h = f.height, lean = f.lean, w = f.halfWidth
            path.move(to: CGPoint(x: t.cx - w, y: baseY))
            path.addCurve(to: CGPoint(x: t.cx + lean, y: baseY - h),
                          control1: CGPoint(x: t.cx + c1[0] * w, y: baseY - c1[1] * h),
                          control2: CGPoint(x: t.cx + c2[0] * w + lean * tipLean, y: baseY - c2[1] * h))
            path.addCurve(to: CGPoint(x: t.cx + w, y: baseY),
                          control1: CGPoint(x: t.cx - c2[0] * w + lean * tipLean, y: baseY - c2[1] * h),
                          control2: CGPoint(x: t.cx - c1[0] * w, y: baseY - c1[1] * h))
            path.closeSubpath()
        }
        return path
    }

    /// The highest canvas y any drawn marker element reaches for these params (smaller is higher), with
    /// the rim stroke, glow, sweep and every visible puff lobe. The keep-out needs it ≥ keepOut.topBandMaxY.
    public static func topmostY(tier: Tier, artSide: Double, params m: Params, spec: IncidentMarkerSpec = .standard) -> Double {
        let unitsPerPt = 256 / artSide
        var top = spec.beaconSweep.center[1] - spec.beaconSweep.radius
        top = min(top, spec.siren.glow.center[1] - m.glowRadius)
        top = min(top, spec.siren.dome.rect[1] - max(spec.siren.outline.widthUnits, spec.siren.outline.minWidthPt * unitsPerPt) / 2)
        let rim = spec.flames.rim.widthPt * unitsPerPt / 2
        for (index, layer) in m.flames.enumerated() {
            for f in layer {
                // A cubic stays inside its control points' hull; the highest is the tip or its control.
                let reach = max(f.height, f.height * spec.flames.shape.leftControl2[1])
                top = min(top, spec.flames.baseY - reach - (index == 0 ? rim : 0))
            }
        }
        for puff in m.puffs where puff.alpha > 0 {
            for lobe in spec.smoke.puffCluster { top = min(top, puff.cy + lobe.dy * puff.r - puff.r * lobe.rScale) }
        }
        return top
    }
}
