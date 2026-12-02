import AppKit
import GitHubPetCore
import QuartzCore

/// The incident marker as a Core Animation layer tree (#179, route A). Every keyframe value is a sample
/// of the shared model (`IncidentMarker.params`). After a state change the app adds animations once, and
/// the render server plays them: ambient, burst and entry do no app work per frame and never invalidate
/// the SwiftUI mascot scene. `root` is in canvas units (0...256, y down once its owner flips it).
final class IncidentMarkerLayers {
    enum Group: CaseIterable { case beacon, smoke, flames, siren }

    let tier: IncidentMarker.Tier, artSide: Double, appearance: IncidentMarkerDrawing.Appearance
    let spec: IncidentMarkerSpec
    let root = CALayer()
    private(set) var groups: [Group: CALayer] = [:]
    let wedge = CALayer()
    let streamGroup = CALayer(), staticGroup = CALayer()
    private(set) var stream: [(layer: CALayer, offset: Double, emitter: IncidentMarkerSpec.Smoke.Emitter)] = []
    private(set) var statics: [CALayer] = []
    private(set) var flames: [CAShapeLayer] = []
    let glow = CALayer(), sirenUnder = CALayer(), lamp = CALayer(), sirenOver = CALayer()
    /// Puff and glow images are drawn at these radii and scaled by `transform.scale.xy`, never `transform.scale`:
    /// that also scales z, and `CALayer.render(in:)` (frame export, render-check mask) drops non-affine transforms.
    static let puffRef = 24.0, glowRef = 38.0
    /// Ambient keyframes: 25 values on the fixed phase grid u = k / ambient.fps, k = 0...24 (the last
    /// duplicates phase 0), built once per tree.
    private(set) var ambientParams: [IncidentMarker.Params] = []
    let flameLayers: [IncidentMarkerSpec.Flames.Nested]

    var loop: Double { spec.ambient.loopMs / 1000 }
    var ambientStep: Double { 1 / spec.ambient.fps }
    var ambientCount: Int { Int((loop / ambientStep).rounded()) }

    init(tier: IncidentMarker.Tier, artSide: Double, appearance: IncidentMarkerDrawing.Appearance, scale: CGFloat,
         spec: IncidentMarkerSpec = .standard) {
        self.tier = tier
        self.artSide = artSide
        self.appearance = appearance
        self.spec = spec
        flameLayers = IncidentMarker.flameLayers(artSide: artSide, spec: spec)
        let layers = IncidentMarker.layers(tier, spec: spec)
        let full = CGRect(x: 0, y: 0, width: 256, height: 256)
        for group in Group.allCases {
            let layer = CALayer()
            layer.frame = full
            groups[group] = layer
        }
        // Sweep and smoke fade per piece (alpha × envelope); flames and siren fade as one composited group.
        groups[.beacon]!.allowsGroupOpacity = false
        groups[.smoke]!.allowsGroupOpacity = false
        groups[.flames]!.allowsGroupOpacity = true
        groups[.siren]!.allowsGroupOpacity = true
        root.bounds = full
        root.anchorPoint = .zero
        let px = scale * CGFloat(artSide) / 256   // pixels per canvas unit
        let unitsPerPoint = 256 / artSide

        // Beacon: one feathered wedge image at angle 0, turned about the sweep centre.
        let sweep = spec.beaconSweep, center = CGPoint(x: sweep.center[0], y: sweep.center[1])
        let wedgeRect = CGRect(x: center.x - sweep.radius, y: center.y - sweep.radius, width: 2 * sweep.radius, height: 2 * sweep.radius)
        wedge.contents = Self.image(wedgeRect, px) {
            IncidentMarkerDrawing.drawSweep($0, angle: 0, alpha: 1, appearance: appearance, spec: spec)
        }
        wedge.bounds = CGRect(origin: .zero, size: wedgeRect.size)
        wedge.position = center
        groups[.beacon]!.addSublayer(wedge)

        // Smoke: one shared three-lobe image at radius puffRef; position, scale and opacity per puff.
        if layers.contains(.smoke) {
            let rr = Self.puffRef, puffRect = CGRect(x: -1.3 * rr, y: -1.3 * rr, width: 2.6 * rr, height: 2.6 * rr)
            let image = Self.image(puffRect, px) {
                IncidentMarkerDrawing.drawPuff($0, cx: 0, cy: 0, r: rr, alpha: 1, appearance: appearance, spec: spec)
            }
            for layer in [streamGroup, staticGroup] {
                layer.frame = full
                layer.allowsGroupOpacity = false
                groups[.smoke]!.addSublayer(layer)
            }
            func puffLayer() -> CALayer {
                let layer = CALayer()
                layer.contents = image
                layer.bounds = CGRect(origin: .zero, size: puffRect.size)
                return layer
            }
            for (emitter, offset) in IncidentMarker.streamPuffs(artSide: artSide, spec: spec) {
                let layer = puffLayer()
                streamGroup.addSublayer(layer)
                stream.append((layer, offset, emitter))
            }
            let minR = spec.sizeOverride(artSide: artSide)?.smokeMinRadius ?? 0
            for puff in spec.smoke.static {
                let layer = puffLayer()
                layer.position = CGPoint(x: puff.cx, y: puff.cy)
                let r = max(minR, puff.r)
                layer.transform = CATransform3DMakeScale(r / rr, r / rr, 1)
                layer.opacity = Float(spec.static.smokeAlphaScale)
                staticGroup.addSublayer(layer)
                statics.append(layer)
            }
        }

        // Flames: one shape layer per nested scale; the outer one carries the 1 pt rim.
        if layers.contains(.flames) {
            for (index, nested) in flameLayers.enumerated() {
                let shape = CAShapeLayer()
                shape.frame = full
                shape.fillColor = IncidentMarkerDrawing.color(nested.token, appearance, spec: spec)
                if index == 0 {
                    shape.strokeColor = IncidentMarkerDrawing.color(spec.flames.rim.token, appearance, spec: spec)
                    shape.lineWidth = spec.flames.rim.widthPt * unitsPerPoint
                }
                shape.contentsScale = px
                groups[.flames]!.addSublayer(shape)
                flames.append(shape)
            }
        }

        // Siren: glow (opacity + scale), the dome under the lamp, the lamp (opacity), then gloss, outline, base.
        let gc = CGPoint(x: spec.siren.glow.center[0], y: spec.siren.glow.center[1]), gr = Self.glowRef
        let glowRect = CGRect(x: gc.x - gr, y: gc.y - gr, width: 2 * gr, height: 2 * gr)
        glow.contents = Self.image(glowRect, px) {
            IncidentMarkerDrawing.drawGlow($0, alpha: 1, radius: gr, appearance: appearance, spec: spec)
        }
        glow.bounds = CGRect(origin: .zero, size: glowRect.size)
        glow.position = gc
        let sirenRect = CGRect(x: 0, y: 190, width: 60, height: 66)   // covers dome, base and outline
        sirenUnder.contents = Self.image(sirenRect, px) { IncidentMarkerDrawing.drawDome($0, appearance: appearance, spec: spec) }
        lamp.contents = Self.image(sirenRect, px) { IncidentMarkerDrawing.drawLamp($0, alpha: 1, appearance: appearance, spec: spec) }
        sirenOver.contents = Self.image(sirenRect, px) {
            IncidentMarkerDrawing.drawSirenTop($0, unitsPerPoint: unitsPerPoint, appearance: appearance, spec: spec)
        }
        for layer in [sirenUnder, lamp, sirenOver] { layer.frame = sirenRect }
        for layer in [glow, sirenUnder, lamp, sirenOver] { groups[.siren]!.addSublayer(layer) }

        for group in Group.allCases { root.addSublayer(groups[group]!) }
        groups[.smoke]!.isHidden = !layers.contains(.smoke)
        groups[.flames]!.isHidden = !layers.contains(.flames)

        ambientParams = (0...ambientCount).map {
            IncidentMarker.params(tier: tier, artSide: artSide, motion: .ambient(u: Double($0) * ambientStep), spec: spec)
        }
    }

    /// Draws `rect` (canvas units) into an image at `pxPerUnit`. The context is deliberately left y-up:
    /// the tree flips y once at its root, so an image drawn in canvas coordinates here shows upright.
    static func image(_ rect: CGRect, _ pxPerUnit: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = max(1, Int((rect.width * pxPerUnit).rounded(.up))), h = max(1, Int((rect.height * pxPerUnit).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(w) / rect.width, y: CGFloat(h) / rect.height)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        draw(ctx)
        return ctx.makeImage()
    }

    var animatedLayers: [CALayer] {
        Array(groups.values) + [wedge, streamGroup, staticGroup, glow, lamp] + stream.map(\.layer) + statics + flames
    }

    var animationCount: Int { animatedLayers.reduce(0) { $0 + ($1.animationKeys()?.count ?? 0) } }

    func paths(_ p: IncidentMarker.Params) -> [CGPath] {
        guard !flames.isEmpty else { return [] }
        return flameLayers.enumerated().map { index, nested in
            IncidentMarker.flamePath(tier: tier, artSide: artSide, layer: nested, shapes: p.flames[index], spec: spec)
        }
    }

    // MARK: Static values

    /// Model values for `params` with no animations: the static frame under suppression or while hidden,
    /// and any fixed instant (snapshots), in one disabled-actions transaction. The still is these explicit
    /// values, never a frozen presentation state.
    func apply(_ m: IncidentMarker.Params) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in animatedLayers { layer.removeAllAnimations() }
        wedge.setValue(m.beaconAngle * .pi / 180, forKeyPath: "transform.rotation.z")
        wedge.opacity = Float(m.beaconAlpha * m.opacity(.beaconSweep))
        glow.opacity = Float(m.glowAlpha)
        glow.setValue(m.glowRadius / Self.glowRef, forKeyPath: "transform.scale.xy")
        lamp.opacity = Float(m.lampAlpha)
        for (shape, path) in zip(flames, paths(m)) { shape.path = path }
        let stills = m.puffs.suffix(statics.count)
        streamGroup.opacity = 1
        staticGroup.opacity = 1
        for ((layer, _, _), puff) in zip(stream, m.puffs) {
            layer.position = CGPoint(x: puff.cx, y: puff.cy)
            layer.setValue(puff.r / Self.puffRef, forKeyPath: "transform.scale.xy")
            layer.opacity = Float(puff.alpha * m.opacity(.smoke))
        }
        for (layer, puff) in zip(statics, stills) { layer.opacity = Float(puff.alpha * m.opacity(.smoke)) }
        groups[.flames]!.opacity = Float(m.opacity(.flames))
        groups[.siren]!.opacity = Float(m.opacity(.siren))
        groups[.beacon]!.opacity = 1
        groups[.smoke]!.opacity = 1
        CATransaction.commit()
    }

    // MARK: Animations

    /// Host time → layer time. Tests that freeze the tree substitute their own mapping.
    var layerTime: (CFTimeInterval, CALayer) -> CFTimeInterval = { $1.convertTime($0, from: nil) }

    /// A keyframe animation with explicit linear keyTimes k/(n−1). Ambient repeats, phased by beginTime and
    /// timeOffset; a one-shot holds its last value (no completion, no removal, no app work at the handoff).
    /// `keyTimes` (0...1) replaces the even spacing where a keyframe sits off the sample grid.
    private func keyframes(_ keyPath: String, _ values: [Any], duration: Double, repeating: Bool, fps: Float,
                           holdsFirst: Bool = false, keyTimes: [Double]? = nil) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: keyPath)
        a.values = values
        a.keyTimes = (keyTimes ?? (0..<values.count).map { Double($0) / Double(values.count - 1) }).map { NSNumber(value: $0) }
        a.calculationMode = .linear
        a.duration = duration
        if repeating {
            a.repeatCount = .infinity
        } else {
            a.isRemovedOnCompletion = false
            a.fillMode = holdsFirst ? .both : .forwards
        }
        a.preferredFrameRateRange = fps >= 30 ? CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
                                              : CAFrameRateRange(minimum: 8, maximum: fps, preferred: fps)
        return a
    }

    /// Adds `a` starting at host time `startHost` with local phase `phase`.
    private func add(_ a: CAKeyframeAnimation, to layer: CALayer, key: String, startHost: CFTimeInterval, phase: Double) {
        a.beginTime = layerTime(startHost, layer)
        a.timeOffset = phase
        layer.add(a, forKey: key)
    }

    private static func mod(_ x: Double, _ m: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: m)
        return r < 0 ? r + m : r
    }

    enum AmbientPart { case rotation, beaconAlpha, glowAndLamp, flames, puffs }

    /// Ambient from `startHost` (model time u there) on the fixed phase grid: beginTime = startHost (in layer
    /// time) and timeOffset = u mod loop. Queued in the future, it is inactive until startHost.
    private func addAmbient(startHost: CFTimeInterval, u: Double, parts: [AmbientPart], key: String = "ambient") {
        let p = ambientParams, phase = Self.mod(u, loop), fps = Float(spec.ambient.fps)
        for part in parts {
            switch part {
            case .rotation:
                add(keyframes("transform.rotation.z", p.map { $0.beaconAngle * .pi / 180 }, duration: loop, repeating: true, fps: fps),
                    to: wedge, key: "\(key).rotation", startHost: startHost, phase: phase)
            case .beaconAlpha:
                add(keyframes("opacity", p.map { $0.beaconAlpha }, duration: loop, repeating: true, fps: fps),
                    to: wedge, key: "\(key).opacity", startHost: startHost, phase: phase)
            case .glowAndLamp:
                add(keyframes("opacity", p.map { $0.glowAlpha }, duration: loop, repeating: true, fps: fps),
                    to: glow, key: "\(key).opacity", startHost: startHost, phase: phase)
                add(keyframes("transform.scale.xy", p.map { $0.glowRadius / Self.glowRef }, duration: loop, repeating: true, fps: fps),
                    to: glow, key: "\(key).scale", startHost: startHost, phase: phase)
                add(keyframes("opacity", p.map { $0.lampAlpha }, duration: loop, repeating: true, fps: fps),
                    to: lamp, key: "\(key).opacity", startHost: startHost, phase: phase)
            case .flames:
                let paths = p.map(self.paths)
                for (index, shape) in flames.enumerated() {
                    add(keyframes("path", paths.map { $0[index] }, duration: loop, repeating: true, fps: fps),
                        to: shape, key: "\(key).path", startHost: startHost, phase: phase)
                }
            case .puffs:
                let life = spec.smoke.lifeMs / 1000
                for (layer, offset, emitter) in stream {
                    let n = ambientCount
                    let puffs = (0...n).map { IncidentMarker.streamPuff(emitter, age: Double($0) / Double(n), artSide: artSide, spec: spec) }
                    let puffPhase = Self.mod(u + offset, life)
                    add(keyframes("position", puffs.map { NSValue(point: CGPoint(x: $0.cx, y: $0.cy)) }, duration: life, repeating: true, fps: fps),
                        to: layer, key: "\(key).position", startHost: startHost, phase: puffPhase)
                    add(keyframes("transform.scale.xy", puffs.map { $0.r / Self.puffRef }, duration: life, repeating: true, fps: fps),
                        to: layer, key: "\(key).scale", startHost: startHost, phase: puffPhase)
                    add(keyframes("opacity", puffs.map { $0.alpha }, duration: life, repeating: true, fps: fps),
                        to: layer, key: "\(key).opacity", startHost: startHost, phase: puffPhase)
                }
            }
        }
    }

    /// What `install` plays.
    enum Playback: Equatable {
        /// A burst that started at host time `start`, at model time u0, fading `fading` (each from
        /// `start` plus its offset, as in `IncidentMarker.Motion.burst`), and blending the flames from the
        /// geometry shown at a tier change (`IncidentMarker.FlameBlend`).
        case burst(start: CFTimeInterval, u0: Double, fading: Set<IncidentMarker.Layer>, fadeOffsets: [IncidentMarker.Layer: Double] = [:],
                   flames: IncidentMarker.FlameBlend? = nil)
        /// The static → ambient entry that started at host time `start` (u = staticPhaseMs there).
        case entry(start: CFTimeInterval)
        case ambient
        /// Ambient with the flames blending from the geometry shown at a tier change.
        case flameBlend(IncidentMarker.FlameBlend)
    }

    /// Removes every animation and installs `playback` at host time `now`, where the model time is `u`: the
    /// burst or the entry with ambient queued at its end, or ambient. Idempotent: the same playback at a
    /// later `now` shows the same values.
    func install(_ playback: Playback, now: CFTimeInterval, u: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in animatedLayers { layer.removeAllAnimations() }
        // Model values under the animations: full opacity for groups and the stream, no still puffs.
        for group in groups.values { group.opacity = 1 }
        streamGroup.opacity = 1
        staticGroup.opacity = 0
        let burstS = spec.timing.burstMs / 1000, settleS = spec.timing.settleMs / 1000, fadeInS = spec.timing.fadeInMs / 1000
        let fps = spec.timing.fps, settle = spec.timing.settleMs / 1000
        func samples(_ length: Double) -> [Double] { (0...Int((length * fps).rounded())).map { Double($0) / fps } }
        /// Sorted, deduplicated sample instants within a0...end.
        func instants(_ all: [Double], from a0: Double, to end: Double) -> [Double] {
            var result: [Double] = []
            for age in all.sorted() where age >= a0 - 1e-9 && age <= end + 1e-9 {
                if let last = result.last, age - last < 1e-6 { continue }
                result.append(age)
            }
            return result
        }

        switch playback {
        case .burst(let t0, let u0, let fading, let offsets, let blend) where now < t0 + burstS:
            func params(_ age: Double) -> IncidentMarker.Params {
                IncidentMarker.params(tier: tier, artSide: artSide, motion: .burst(age: age, u0: u0, fading: fading, flames: blend), spec: spec)
            }
            let p = samples(burstS).map(params)
            // A pending burst (prepared ahead of its start): ambient plays until it starts.
            if now < t0 { addAmbient(startHost: now, u: u, parts: blend == nil ? [.beaconAlpha, .flames] : [.beaconAlpha], key: "pending") }
            add(keyframes("opacity", p.map { $0.beaconAlpha }, duration: burstS, repeating: false, fps: 30),
                to: wedge, key: "burst.opacity", startHost: t0, phase: 0)
            var flamesEnd = burstS
            if let blend {
                // Flames after a tier change: one animation from the change (before the burst, if pending) on the
                // burst's grid plus the change and the blend's end, so the shown geometry is kept exactly at the
                // change. A blend that outlasts the burst runs on, with the burst's ambient values, to its end.
                let offset = blend.startU - u0, a0 = min(0, offset)
                flamesEnd = max(burstS, offset + settle)
                let before: [Double] = samples(-a0).map { a0 + $0 }.filter { $0 < -1e-9 }
                let ages = instants(before + samples(flamesEnd) + [offset, offset + settle], from: a0, to: flamesEnd)
                let paths = ages.map { self.paths(params($0)) }
                let keyTimes = ages.map { ($0 - a0) / (flamesEnd - a0) }
                for (index, shape) in flames.enumerated() {
                    add(keyframes("path", paths.map { $0[index] }, duration: flamesEnd - a0, repeating: false, fps: 30, keyTimes: keyTimes),
                        to: shape, key: "burst.path", startHost: t0 + a0, phase: 0)
                }
            } else {
                let paths = p.map(self.paths)
                for (index, shape) in flames.enumerated() {
                    add(keyframes("path", paths.map { $0[index] }, duration: burstS, repeating: false, fps: 30),
                        to: shape, key: "burst.path", startHost: t0, phase: 0)
                }
            }
            let fade = samples(fadeInS).map { IncidentMarker.Motion.burst(age: $0, u0: u0, fading: fading).state(spec).envelope }
            for layer in fading {
                let group: Group = switch layer { case .beaconSweep: .beacon; case .smoke: .smoke; case .flames: .flames; case .siren: .siren }
                // Held at 0 until its fade starts, so a fading layer never shows before its fade-in; a
                // replacing burst's carried fade continues from where it was.
                add(keyframes("opacity", fade, duration: fadeInS, repeating: false, fps: 30, holdsFirst: true),
                    to: groups[group]!, key: "burst.envelope", startHost: t0 + (offsets[layer] ?? 0), phase: 0)
            }
            // The sweep angle, glow, lamp and smoke are the same in the burst as in ambient: one animation.
            addAmbient(startHost: now, u: u, parts: [.rotation, .glowAndLamp, .puffs])
            addAmbient(startHost: t0 + burstS, u: u0 + burstS, parts: [.beaconAlpha])
            addAmbient(startHost: t0 + flamesEnd, u: u0 + flamesEnd, parts: [.flames])
        case .entry(let e) where now < e + settleS:
            let p = samples(settleS).map { IncidentMarker.params(tier: tier, artSide: artSide, motion: .entry(age: $0), spec: spec) }
            add(keyframes("opacity", p.map { $0.beaconAlpha }, duration: settleS, repeating: false, fps: 30),
                to: wedge, key: "entry.opacity", startHost: e, phase: 0)
            add(keyframes("opacity", p.map { $0.glowAlpha }, duration: settleS, repeating: false, fps: 30),
                to: glow, key: "entry.opacity", startHost: e, phase: 0)
            add(keyframes("transform.scale.xy", p.map { $0.glowRadius / Self.glowRef }, duration: settleS, repeating: false, fps: 30),
                to: glow, key: "entry.scale", startHost: e, phase: 0)
            add(keyframes("opacity", p.map { $0.lampAlpha }, duration: settleS, repeating: false, fps: 30),
                to: lamp, key: "entry.opacity", startHost: e, phase: 0)
            let paths = p.map(self.paths)
            for (index, shape) in flames.enumerated() {
                add(keyframes("path", paths.map { $0[index] }, duration: settleS, repeating: false, fps: 30),
                    to: shape, key: "entry.path", startHost: e, phase: 0)
            }
            // The puff stream fades in (1 − static weight) while the four still puffs fade out.
            let ws = samples(settleS).map { IncidentMarker.Motion.entry(age: $0).state(spec).staticWeight }
            add(keyframes("opacity", ws.map { 1 - $0 }, duration: settleS, repeating: false, fps: 30),
                to: streamGroup, key: "entry.opacity", startHost: e, phase: 0)
            add(keyframes("opacity", ws, duration: settleS, repeating: false, fps: 30),
                to: staticGroup, key: "entry.opacity", startHost: e, phase: 0)
            let staticPhase = spec.ambient.staticPhaseMs / 1000
            addAmbient(startHost: now, u: u, parts: [.rotation, .puffs])
            addAmbient(startHost: e + settleS, u: staticPhase + settleS, parts: [.beaconAlpha, .glowAndLamp, .flames])
        case .flameBlend(let blend) where u < blend.startU + settle:
            // Ambient with one path animation over the blend (from the change, on the 30 fps grid from it, on
            // every ambient keyframe and at its end), then the ambient flames, which it meets with no step.
            let start = now + (blend.startU - u), step = 1 / spec.ambient.fps
            let grid = stride(from: (blend.startU / step).rounded(.up), through: ((blend.startU + settle) / step).rounded(.down), by: 1)
                .map { $0 * step - blend.startU }
            let ages = instants(samples(settle) + grid + [settle], from: 0, to: settle)
            let paths = ages.map {
                self.paths(IncidentMarker.params(tier: tier, artSide: artSide, motion: .ambient(u: blend.startU + $0, flames: blend), spec: spec))
            }
            for (index, shape) in flames.enumerated() {
                add(keyframes("path", paths.map { $0[index] }, duration: settle, repeating: false, fps: 30, keyTimes: ages.map { $0 / settle }),
                    to: shape, key: "blend.path", startHost: start, phase: 0)
            }
            addAmbient(startHost: now, u: u, parts: [.rotation, .beaconAlpha, .glowAndLamp, .puffs])
            addAmbient(startHost: start + settle, u: blend.startU + settle, parts: [.flames])
        default:
            addAmbient(startHost: now, u: u, parts: [.rotation, .beaconAlpha, .glowAndLamp, .flames, .puffs])
        }
        CATransaction.commit()
    }
}
