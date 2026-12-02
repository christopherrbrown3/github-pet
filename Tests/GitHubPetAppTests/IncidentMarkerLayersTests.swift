import AppKit
import Foundation
import QuartzCore
import Testing
@testable import GitHubPetCore
@testable import GitHubPet

/// #179 route A: the live Core Animation tree against the shared model. Layer time is frozen (speed 0)
/// and scrubbed, so each sample is the presentation state at an exact instant. Presentation layers exist
/// only for trees committed to a window, so the trees live in one transparent, click-through window.
@Suite(.serialized) @MainActor struct IncidentMarkerLayersTests {
    private static let window: NSWindow = {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 256, height: 256), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        window.contentView = view
        window.orderFrontRegardless()
        return window
    }()

    private static let H: CFTimeInterval = 1000   // an arbitrary host instant; layer time is frozen and scrubbed
    private static let all = Set(IncidentMarker.Layer.allCases)

    /// A frozen host for one tree: host time h maps to layer time h.
    @MainActor private final class Scrub {
        let host = CALayer()
        let layers: IncidentMarkerLayers
        init(_ layers: IncidentMarkerLayers) {
            self.layers = layers
            layers.layerTime = { time, _ in time }
            host.bounds = CGRect(x: 0, y: 0, width: 256, height: 256)
            host.anchorPoint = .zero
            host.speed = 0
            layers.root.position = CGPoint(x: 0, y: 256)
            layers.root.transform = CATransform3DMakeScale(1, -1, 1)
            host.addSublayer(layers.root)
            IncidentMarkerLayersTests.window.contentView!.layer!.sublayers?.forEach { $0.removeFromSuperlayer() }
            IncidentMarkerLayersTests.window.contentView!.layer!.addSublayer(host)
            CATransaction.flush()
        }
        func at(_ h: CFTimeInterval) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host.timeOffset = h
            CATransaction.commit()
            CATransaction.flush()
        }
        func flamePoints() -> [CGPoint] { layers.flames.flatMap { points(($0.presentation() ?? $0).path) } }
        func angle() -> Double { ((layers.wedge.presentation() ?? layers.wedge).value(forKeyPath: "transform.rotation.z") as! Double) * 180 / .pi }
    }

    /// Path points; Core Animation's interpolated paths add a lineTo back to the start before each close
    /// (geometrically the same), so lines are skipped.
    nonisolated private static func points(_ path: CGPath?) -> [CGPoint] {
        var result: [CGPoint] = []
        path?.applyWithBlock { e in
            let n: Int
            switch e.pointee.type {
            case .moveToPoint: n = 1
            case .addQuadCurveToPoint: n = 2
            case .addCurveToPoint: n = 3
            default: n = 0
            }
            for i in 0..<n { result.append(e.pointee.points[i]) }
        }
        return result
    }

    private func step(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        #expect(a.count == b.count && !a.isEmpty)
        return zip(a, b).map { Double(hypot($0.x - $1.x, $0.y - $1.y)) }.max() ?? .infinity
    }

    /// The nonzero-phase tier-rise seam: major → critical at an off-grid u0 = 3.37. Ambient was playing; the
    /// burst replaces it and later hands back to the queued ambient. Neither join steps (it was ~0.71 units).
    @Test(arguments: [64.0, 256])
    func tierRiseAtAnOffGridPhaseJoinsAmbientWithNoStep(artSide: Double) {
        let H = Self.H, u0 = 3.37
        let layers = IncidentMarkerLayers(tier: .critical, artSide: artSide, appearance: .light, scale: 2)
        let s = Scrub(layers)
        layers.install(.ambient, now: H - 1, u: u0 - 1)
        s.at(H - 1e-5)
        let before = s.flamePoints(), angleBefore = s.angle()
        layers.install(.burst(start: H, u0: u0, fading: [.smoke]), now: H, u: u0)
        s.at(H + 1e-5)
        #expect(step(before, s.flamePoints()) < 0.02, "burst start")
        #expect(abs(s.angle() - angleBefore) < 0.01)
        s.at(H + 6 - 1e-5)
        let end = s.flamePoints()
        s.at(H + 6 + 1e-5)
        #expect(step(end, s.flamePoints()) < 0.02, "burst end → queued ambient")
        // And the presented ambient after the handoff is the model's ambient keyframes.
        s.at(H + 6 + 0.33)   // u = 9.70, on the 0.1 s grid
        let model = IncidentMarker.params(tier: .critical, artSide: artSide, motion: .ambient(u: 9.7))
        #expect(step(s.flamePoints(), layers.paths(model).flatMap { Self.points($0) }) < 0.02)
    }

    @Test func newIncidentBurstFollowsTheModelKeyframesAndFadesIn() {
        let H = Self.H
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 128, appearance: .dark, scale: 2)
        let s = Scrub(layers)
        layers.install(.burst(start: H, u0: 0, fading: Self.all), now: H, u: 0)
        for age in [0.0, 1.2, 3.0, 5.9] {
            s.at(H + age)
            let model = IncidentMarker.params(tier: .critical, artSide: 128, motion: .burst(age: age, u0: 0, fading: Self.all))
            #expect(step(s.flamePoints(), layers.paths(model).flatMap { Self.points($0) }) < 0.02, "age \(age)")
            let flames = layers.groups[.flames]!
            #expect(abs(Double((flames.presentation() ?? flames).opacity) - model.envelope) < 0.003)
        }
    }

    /// A burst prepared ahead of its start (the driver's lead): ambient keeps playing and a fading layer
    /// stays at 0 until the first fade-in frame, which is never skipped.
    @Test func pendingBurstHoldsTheFadeInAndKeepsAmbient() {
        let H = Self.H, t0 = H + 0.15, u0 = 3.5
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 2)
        let s = Scrub(layers)
        layers.install(.burst(start: t0, u0: u0, fading: [.smoke]), now: H, u: u0 - 0.15)
        s.at(H + 0.05)
        let smoke = layers.groups[.smoke]!
        #expect((smoke.presentation() ?? smoke).opacity == 0)
        let ambient = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: u0 - 0.1))
        #expect(step(s.flamePoints(), layers.paths(ambient).flatMap { Self.points($0) }) < 0.02)
        s.at(t0 - 1e-5)
        let before = s.flamePoints()
        s.at(t0 + 1e-5)
        #expect(step(before, s.flamePoints()) < 0.02)
        #expect((smoke.presentation() ?? smoke).opacity < 0.01, "the first fade-in frame plays")
        s.at(t0 + 0.15)
        #expect((smoke.presentation() ?? smoke).opacity > 0.3)
    }

    /// A second event while a burst is pending or running (#179 review): the replacing install shows what
    /// was on screen at that instant, with no opacity or flame snap, and keeps fading in what was fading.
    @Test(arguments: [0.05, 0.25, 3.1, 5.8])
    func replacingAPendingOrRunningBurstKeepsWhatIsShown(at: Double) {
        let H = Self.H, m0 = Date(timeIntervalSinceReferenceDate: 1024)
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 2)
        let s = Scrub(layers)
        var driver = IncidentMarkerDriver()
        driver.recompute(shown: true, visible: true, suppressed: false, now: m0)
        driver.incidentEvent(fromTier: nil, now: m0)
        IncidentMarkerLayerView.play(layers, driver: driver, tier: .critical, markerNow: m0, hostNow: H)
        func shown() -> (flames: [CGPoint], opacities: [Float], beacon: Float) {
            (s.flamePoints(), IncidentMarkerLayers.Group.allCases.map { (layers.groups[$0]!.presentation() ?? layers.groups[$0]!).opacity },
             (layers.wedge.presentation() ?? layers.wedge).opacity)
        }
        s.at(H + at)
        let before = shown()
        // A new incident at the same tier: nothing new to fade in, so everything shown must carry over.
        driver.incidentEvent(fromTier: .critical, now: m0 + at)
        IncidentMarkerLayerView.play(layers, driver: driver, tier: .critical, markerNow: m0 + at, hostNow: H + at)
        s.at(H + at)
        let after = shown()
        #expect(step(before.flames, after.flames) < 0.05, "flames at \(at) s")
        for (a, b) in zip(before.opacities, after.opacities) { #expect(abs(a - b) < 0.003, "group opacity \(a) → \(b) at \(at) s") }
        #expect(abs(before.beacon - after.beacon) < 0.003)
        s.at(H + at + 0.5)
        #expect(shown().opacities.allSatisfy { $0 > 0.997 }, "the carried fade-in completes")
    }

    /// Major → critical while a major burst is pending or running (#179 review): the view rebuilds the tree
    /// for critical, and its flames start on the geometry the major tree was presenting, with the opacity
    /// and sweep it had, then blend to critical's on the render server (one install, no timer).
    @Test(arguments: [0.05, 0.25, 3.1, 5.8])
    func anInterruptedTierRiseKeepsTheShownFlamesThenBlendsToCritical(at: Double) {
        let H = Self.H, m0 = Date(timeIntervalSinceReferenceDate: 1024), settle = 0.6
        var driver = IncidentMarkerDriver()
        driver.recompute(shown: true, visible: true, suppressed: false, now: m0)
        driver.setTier(.major, now: m0)
        driver.incidentEvent(fromTier: nil, now: m0)
        let major = IncidentMarkerLayers(tier: .major, artSide: 256, appearance: .light, scale: 2)
        let s1 = Scrub(major)
        IncidentMarkerLayerView.play(major, driver: driver, tier: .major, markerNow: m0, hostNow: H)
        func opacities(_ layers: IncidentMarkerLayers) -> [Float] {
            [IncidentMarkerLayers.Group.beacon, .flames, .siren].map { (layers.groups[$0]!.presentation() ?? layers.groups[$0]!).opacity }
                + [(layers.wedge.presentation() ?? layers.wedge).opacity]
        }
        s1.at(H + at)
        let flamesBefore = s1.flamePoints(), opacityBefore = opacities(major), angleBefore = s1.angle()

        driver.setTier(.critical, now: m0 + at)
        driver.incidentEvent(fromTier: .major, now: m0 + at)
        let critical = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 2)
        let s2 = Scrub(critical)
        IncidentMarkerLayerView.play(critical, driver: driver, tier: .critical, markerNow: m0 + at, hostNow: H + at)
        let animations = critical.animationCount
        s2.at(H + at)
        #expect(step(flamesBefore, s2.flamePoints()) < 0.05, "the major flames shown at \(at) s carry over")
        for (a, b) in zip(opacityBefore, opacities(critical)) { #expect(abs(a - b) < 0.003, "opacity \(a) → \(b) at \(at) s") }
        #expect(abs(s2.angle() - angleBefore) < 0.01)

        // Mid-blend and after it, the presented flames are the model's: between the tiers, then critical's.
        func plain(_ t: Double) -> (blended: IncidentMarker.Params, critical: IncidentMarker.Params) {
            let motion = driver.motion(at: m0 + at + t, tier: .critical)!
            guard case .burst(let age, let u0, let fading, let offsets, _) = motion else { fatalError("expected the burst") }
            return (IncidentMarker.params(tier: .critical, artSide: 256, motion: motion),
                    IncidentMarker.params(tier: .critical, artSide: 256, motion: .burst(age: age, u0: u0, fading: fading, fadeOffsets: offsets)))
        }
        for t in [settle / 2, settle + 0.2] {
            s2.at(H + at + t)
            #expect(step(s2.flamePoints(), critical.paths(plain(t).blended).flatMap { Self.points($0) }) < 0.05, "\(t) s after the rise")
        }
        #expect(flameHeightGap(plain(settle / 2).blended, plain(settle / 2).critical) > 5, "halfway, short of critical's flames")
        #expect(flameHeightGap(plain(settle + 0.2).blended, plain(settle + 0.2).critical) < 1e-9, "critical's flames once blended")
        #expect(critical.animationCount == animations, "the render server plays the blend; nothing is added after the install")
    }

    /// PM (dev-179): critical → major during a burst (1.3 s) or in ambient (8.13 s, off the grid), then a
    /// re-escalation mid-blend. The rebuilt tree starts on the flames the old tree was presenting and blends
    /// to the new tier on the render server (one install each, no timer); the drop starts no burst and keeps
    /// no smoke; after the blend the flames are the tier's as keyframed.
    @Test(arguments: [(64.0, 1.3), (256, 1.3), (64, 8.13), (256, 8.13)])
    func aDropAndAReEscalationBlendFromThePresentedFlames(artSide: Double, at: Double) {
        let H = Self.H, m0 = Date(timeIntervalSinceReferenceDate: 1024), settle = 0.6
        var driver = IncidentMarkerDriver()
        driver.recompute(shown: true, visible: true, suppressed: false, now: m0)
        driver.setTier(.critical, now: m0)
        driver.incidentEvent(fromTier: nil, now: m0)
        func tree(_ tier: IncidentMarker.Tier, at t: Double) -> (IncidentMarkerLayers, Scrub) {
            let layers = IncidentMarkerLayers(tier: tier, artSide: artSide, appearance: .light, scale: 2)
            let scrub = Scrub(layers)
            IncidentMarkerLayerView.play(layers, driver: driver, tier: tier, markerNow: m0 + t, hostNow: H + t)
            return (layers, scrub)
        }
        func opacities(_ layers: IncidentMarkerLayers) -> [Float] {
            [IncidentMarkerLayers.Group.beacon, .flames, .siren].map { (layers.groups[$0]!.presentation() ?? layers.groups[$0]!).opacity }
                + [(layers.wedge.presentation() ?? layers.wedge).opacity]
        }
        let (critical, s1) = tree(.critical, at: 0)
        s1.at(H + at)
        let before = s1.flamePoints(), opacityBefore = opacities(critical)

        let burst = driver.burst
        driver.setTier(.major, now: m0 + at)
        #expect(driver.burst == burst, "a drop starts no burst")
        let (major, s2) = tree(.major, at: at)
        let animations = major.animationCount
        s2.at(H + at)
        #expect(step(before, s2.flamePoints()) < 0.05, "the critical flames shown at \(at) s carry over")
        for (a, b) in zip(opacityBefore, opacities(major)) { #expect(abs(a - b) < 0.003, "opacity \(a) → \(b) at \(at) s") }
        #expect(major.groups[.smoke]!.isHidden, "no smoke held after the drop")
        s2.at(H + at + settle / 2)
        let model = IncidentMarker.params(tier: .major, artSide: artSide, motion: driver.motion(at: m0 + at + settle / 2, tier: .major)!)
        #expect(step(s2.flamePoints(), major.paths(model).flatMap { Self.points($0) }) < 0.05, "mid-blend is the model's")
        // After the blend, on the 0.1 s grid of u: major's flames as keyframed (burst or ambient).
        let after = ((at + settle + 0.15) / 0.1).rounded(.up) * 0.1 - at
        s2.at(H + at + after)
        let plain: IncidentMarker.Motion = switch driver.motion(at: m0 + at + after, tier: .major)! {
        case .burst(let a, let u0, let f, let o, _): .burst(age: a, u0: u0, fading: f, fadeOffsets: o)
        case .ambient(let u, _): .ambient(u: u)
        case let other: other
        }
        let settled = IncidentMarker.params(tier: .major, artSide: artSide, motion: plain)
        #expect(step(s2.flamePoints(), major.paths(settled).flatMap { Self.points($0) }) < 0.05, "major's flames after the blend")
        #expect(major.animationCount == animations, "the render server plays the blend; nothing is added after the install")

        // Re-escalation mid-blend (an incident event): from the presented mid-blend flames, not major's.
        s2.at(H + at + 0.3)
        let midBlend = s2.flamePoints()
        driver.setTier(.critical, now: m0 + at + 0.3)
        driver.incidentEvent(fromTier: .major, now: m0 + at + 0.3)
        let (again, s3) = tree(.critical, at: at + 0.3)
        s3.at(H + at + 0.3)
        #expect(step(midBlend, s3.flamePoints()) < 0.05, "re-escalation starts on the shown flames")
        _ = again
    }

    private func flameHeightGap(_ a: IncidentMarker.Params, _ b: IncidentMarker.Params) -> Double {
        zip(a.flames, b.flames).flatMap { zip($0, $1).map { abs($0.height - $1.height) } }.max() ?? 0
    }

    @Test func entryStartsOnTheStaticFrame() {
        let H = Self.H
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 2)
        let s = Scrub(layers)
        layers.install(.entry(start: H), now: H, u: 2.3)
        s.at(H)
        let still = IncidentMarker.params(tier: .critical, artSide: 256, motion: .still)
        #expect(step(s.flamePoints(), layers.paths(still).flatMap { Self.points($0) }) < 0.02)
        let angle = s.angle(), wanted = still.beaconAngle
        #expect(abs((angle - wanted + 540).truncatingRemainder(dividingBy: 360) - 180) < 0.01)
        let staticGroup = layers.staticGroup.presentation() ?? layers.staticGroup
        #expect(abs(staticGroup.opacity - 1) < 0.003, "the four still puffs are fully there at the entry's start")
    }

    @Test func staticFrameIsExplicitModelValuesWithNoAnimations() {
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 2)
        layers.install(.ambient, now: Self.H, u: 1.3)
        #expect(layers.animationCount > 0)
        let still = IncidentMarker.params(tier: .critical, artSide: 256, motion: .still)
        layers.apply(still)
        #expect(layers.animationCount == 0)
        #expect(abs((layers.wedge.value(forKeyPath: "transform.rotation.z") as! Double) * 180 / .pi - -105) < 1e-6)
        #expect(abs(Double(layers.wedge.opacity) - 0.34) < 1e-6 && abs(Double(layers.glow.opacity) - 0.6) < 1e-6)
        #expect(layers.lamp.opacity == 0)
        #expect(layers.statics.allSatisfy { abs(Double($0.opacity) - 0.8) < 1e-6 } && layers.stream.allSatisfy { $0.layer.opacity == 0 })
    }

    /// Pixel parity: the live tree at the static frame vs the CoreGraphics renderer fixed-date snapshots use.
    @Test func layerTreeMatchesTheSnapshotRenderer() throws {
        let layout = MascotLayout(artSide: 256)
        for tier in [IncidentMarker.Tier.minor, .critical] {
            let still = IncidentMarker.params(tier: tier, artSide: 256, motion: .still)
            let native = try #require(IncidentMarkerLayerView.alphaBitmap(tier: tier, layout: layout, params: still,
                                                                          appearance: .light, scale: 1)).alpha
            let size = layout.panelSize, width = Int(size.width), height = Int(size.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            pixels.withUnsafeMutableBytes { buffer in
                let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                let slot = IncidentMarker.frame(in: layout), art = layout.artFrame
                ctx.clip(to: slot)
                ctx.translateBy(x: art.minX, y: art.maxY)
                ctx.scaleBy(x: art.width / 256, y: -art.width / 256)
                IncidentMarkerDrawing.draw(ctx, tier: tier, artSide: 256, params: still, appearance: .light)
            }
            let drawn = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
            let diffs = zip(native, drawn).map { abs(Int($0) - Int($1)) }
            let mean = Double(diffs.reduce(0, +)) / Double(diffs.count)
            #expect(mean < 1.0, "\(tier): mean alpha difference \(mean)")
            #expect(native.contains { $0 > 0 })
        }
    }

    /// The live view changes layers only when what it shows changes: equal inputs (SwiftUI updates, ticks,
    /// hover) install nothing, hidden and suppressed have no animations, reveal adds ambient.
    @Test func liveViewInstallsOnlyOnChangeAndNeverAnimatesWhileHidden() {
        let view = IncidentMarkerLayerView(frame: CGRect(x: 0, y: 0, width: 256, height: 273))
        Self.window.contentView!.subviews.forEach { $0.removeFromSuperview() }
        Self.window.contentView!.addSubview(view)
        let start = Date(timeIntervalSinceReferenceDate: 5000)
        var driver = IncidentMarkerDriver()
        driver.recompute(shown: true, visible: true, suppressed: false, now: start)
        let layout = MascotLayout(artSide: 256)
        var tier: IncidentMarker.Tier? = .major
        view.markerClock = { start }
        view.inputs = { .init(tier: tier, layout: layout, driver: driver) }
        view.refresh()
        #expect((view.markers?.animationCount ?? 0) > 0, "ambient plays")
        let installs = view.installCount
        for _ in 0..<5 { view.refresh() }
        #expect(view.installCount == installs, "equal inputs install nothing")

        driver.recompute(shown: true, visible: false, suppressed: false, now: start + 3)
        view.refresh()
        #expect(view.markers?.animationCount == 0, "hidden: no animations")
        driver.recompute(shown: true, visible: true, suppressed: true, now: start + 4)
        view.refresh()
        #expect(view.markers?.animationCount == 0, "suppressed: no animations")
        driver.recompute(shown: true, visible: true, suppressed: false, now: start + 5)
        view.refresh()
        #expect((view.markers?.animationCount ?? 0) > 0, "the entry, then ambient")
        tier = nil
        driver.recompute(shown: false, visible: true, suppressed: false, now: start + 6)
        view.refresh()
        #expect(view.markers == nil, "not shown: the layers are removed")
        view.removeFromSuperview()
    }
}
