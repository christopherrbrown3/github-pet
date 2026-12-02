import AppKit
import QuartzCore
import Testing
@testable import GitHubPetCore
@testable import GitHubPet

/// #179: what `CALayer.render(in:)` rasterizes from the live tree (the native frame export and the render-check
/// mask) is the animated puff and glow size. Scale animations keep every transform affine: a `transform.scale`
/// value also scales z, and `render(in:)` drops non-affine transforms, so it drew every puff at the reference
/// radius 24 and the glow at 38 while the window server drew the animated sizes.
@Suite(.serialized) @MainActor struct IncidentMarkerRasterTests {
    private static let side = 512, pad = 128.0
    private static let window: NSWindow = {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 512, height: 512), styleMask: [.borderless],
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
    private static let H: CFTimeInterval = 1000

    /// Alpha bounding box (pixels) of `draw` on a padded canvas, so nothing is clipped at the art's edge.
    private static func box(_ draw: (CGContext) -> Void) -> CGSize {
        var px = [UInt8](repeating: 0, count: side * side * 4)
        px.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            draw(ctx)
        }
        var minX = side, maxX = -1, minY = side, maxY = -1
        for y in 0..<side { for x in 0..<side where px[(y * side + x) * 4 + 3] > 2 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        return CGSize(width: max(0, maxX - minX + 1), height: max(0, maxY - minY + 1))
    }

    /// The model drawn as the tree composites it (the shared image at full alpha, then the layer's opacity).
    private static func vector(_ alpha: Double, _ draw: (CGContext) -> Void) -> CGSize {
        box { ctx in
            ctx.translateBy(x: pad, y: pad)
            ctx.setAlpha(alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(ctx)
            ctx.endTransparencyLayer()
        }
    }

    /// One tree on a frozen host, playing ambient from u = 0, with only `visible` drawn.
    private func tree(_ visible: (IncidentMarkerLayers) -> [CALayer]) -> (CALayer, IncidentMarkerLayers) {
        let layers = IncidentMarkerLayers(tier: .critical, artSide: 256, appearance: .light, scale: 1)
        layers.layerTime = { time, _ in time }
        let host = CALayer()
        host.bounds = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        host.anchorPoint = .zero
        host.speed = 0
        layers.root.position = CGPoint(x: Self.pad, y: 256 + Self.pad)
        layers.root.transform = CATransform3DMakeScale(1, -1, 1)
        host.addSublayer(layers.root)
        let shown = visible(layers)
        for layer in layers.groups.values.flatMap({ $0.sublayers ?? [] }) + layers.stream.map(\.layer) + layers.statics + layers.flames {
            layer.isHidden = !shown.contains { $0 === layer || $0.superlayer === layer || $0.superlayer?.superlayer === layer }
        }
        Self.window.contentView!.layer!.sublayers?.forEach { $0.removeFromSuperlayer() }
        Self.window.contentView!.layer!.addSublayer(host)
        CATransaction.flush()
        layers.install(.ambient, now: Self.H, u: 0)
        return (host, layers)
    }

    private func scrub(_ host: CALayer, _ t: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.timeOffset = Self.H + t
        CATransaction.commit()
        CATransaction.flush()
    }

    private func close(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2 }

    /// A stream puff while it grows (r 12.4 → 23.9) is drawn at its animated radius, not the reference 24.
    @Test func puffsRasterizeAtTheirAnimatedRadius() {
        let (host, layers) = tree { [$0.stream[0].layer] }
        let (puff, offset, emitter) = layers.stream[0], life = layers.spec.smoke.lifeMs / 1000
        let full = IncidentMarker.streamPuff(emitter, age: 1, artSide: 256)
        for t in [0.1, 0.2, 0.3, 0.6, 1.2, 2.0] {
            scrub(host, t)
            let p = IncidentMarker.streamPuff(emitter, age: (t + offset).truncatingRemainder(dividingBy: life) / life, artSide: 256)
            #expect(CATransform3DIsAffine((puff.presentation() ?? puff).transform), "t \(t)")
            let native = Self.box { (host.presentation() ?? host).render(in: $0) }
            let model = Self.vector(p.alpha) {
                IncidentMarkerDrawing.drawPuff($0, cx: p.cx, cy: p.cy, r: p.r, alpha: 1, appearance: .light)
            }
            #expect(close(native, model), "t \(t): r \(p.r) native \(native) model \(model)")
            if p.r < 20 {
                let reference = Self.vector(p.alpha) {
                    IncidentMarkerDrawing.drawPuff($0, cx: p.cx, cy: p.cy, r: full.r, alpha: 1, appearance: .light)
                }
                #expect(native.width < reference.width - 8, "t \(t): smaller than the reference radius")
            }
        }
    }

    /// The glow pulse (radius 30 → 38) is drawn at its animated radius.
    @Test func glowRasterizesAtItsAnimatedRadius() {
        let (host, layers) = tree { [$0.glow] }
        var radii: [Double] = []
        for t in stride(from: 0.0, to: 2.5, by: 0.3) {
            scrub(host, t)
            let p = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: t))
            #expect(CATransform3DIsAffine((layers.glow.presentation() ?? layers.glow).transform), "t \(t)")
            let native = Self.box { (host.presentation() ?? host).render(in: $0) }
            let model = Self.vector(p.glowAlpha) { IncidentMarkerDrawing.drawGlow($0, alpha: 1, radius: p.glowRadius, appearance: .light) }
            #expect(close(native, model), "t \(t): r \(p.glowRadius) native \(native) model \(model)")
            radii.append(p.glowRadius)
        }
        #expect((radii.max() ?? 0) - (radii.min() ?? 0) > 4, "the sampled instants span the pulse")
    }

    /// The model values `apply` sets (stills, snapshots, the render-check mask) are drawn at their radii too.
    @Test func appliedValuesRasterizeAtTheirRadius() {
        let (host, layers) = tree { [$0.stream[0].layer, $0.glow] }
        let p = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: 0.3))
        layers.apply(p)
        CATransaction.flush()
        let puff = p.puffs[0]
        #expect(CATransform3DIsAffine(layers.stream[0].layer.transform) && CATransform3DIsAffine(layers.glow.transform))
        let native = Self.box { host.render(in: $0) }
        let model = Self.box { ctx in
            ctx.translateBy(x: Self.pad, y: Self.pad)
            for (alpha, draw) in [(p.glowAlpha, { (c: CGContext) in IncidentMarkerDrawing.drawGlow(c, alpha: 1, radius: p.glowRadius, appearance: .light) }),
                                  (puff.alpha, { (c: CGContext) in IncidentMarkerDrawing.drawPuff(c, cx: puff.cx, cy: puff.cy, r: puff.r, alpha: 1, appearance: .light) })] {
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                draw(ctx)
                ctx.endTransparencyLayer()
            }
        }
        #expect(close(native, model), "native \(native) model \(model)")
    }
}
