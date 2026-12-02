import AppKit
import GitHubPetCore
import QuartzCore

/// The live incident marker (#179): a layer-backed view behind the mascot's hosting view that holds the
/// Core Animation tree (`IncidentMarkerLayers`), clipped to `IncidentMarker.frame(in:)`. It changes
/// layers only when what it shows changes (tier, size, appearance, scale, or the driver's eligibility,
/// epoch, burst or entry); SwiftUI updates, idle and hover never re-add animations.
final class IncidentMarkerLayerView: NSView {
    /// Everything the layers depend on. Equal inputs install nothing.
    struct Inputs: Equatable {
        var tier: IncidentMarker.Tier?
        var layout: MascotLayout
        var driver: IncidentMarkerDriver
    }

    private let clip = CALayer()
    private(set) var markers: IncidentMarkerLayers?
    private var installed: (inputs: Inputs, appearance: IncidentMarkerDrawing.Appearance, scale: CGFloat)?
    /// Marker clock now (the driver's dates are on it, `AppModel.markerClock`); host time is CACurrentMediaTime.
    var markerClock: () -> Date = { Date() }
    var inputs: () -> Inputs? = { nil }
    /// Installs since launch (rebuilds plus reinstalls): QA and tests read it to show no per-frame work.
    private(set) var installCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(clip)
        clip.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    private var appearanceName: IncidentMarkerDrawing.Appearance {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// Recomputes what to show from current state and changes layers only if it differs.
    func refresh() {
        let current = inputs()
        let appearance = appearanceName, scale = window?.backingScaleFactor ?? 2
        if let installed, installed.inputs == current, installed.appearance == appearance, installed.scale == scale { return }
        guard let current, let tier = current.tier, current.driver.eligibility != .notShown else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            markers?.root.removeFromSuperlayer()
            markers = nil
            CATransaction.commit()
            installed = current.map { ($0, appearance, scale) }
            return
        }
        let artSide = Double(current.layout.artSide)
        let rebuild = markers.map { $0.tier != tier || $0.artSide != artSide || $0.appearance != appearance } ?? true
            || installed?.scale != scale || installed?.inputs.layout != current.layout
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if rebuild {
            markers?.root.removeFromSuperlayer()
            let layers = IncidentMarkerLayers(tier: tier, artSide: artSide, appearance: appearance, scale: scale)
            place(layers, layout: current.layout)
            markers = layers
        }
        CATransaction.commit()
        installed = (current, appearance, scale)
        if let markers { Self.play(markers, driver: current.driver, tier: tier, markerNow: markerClock(), hostNow: CACurrentMediaTime()) }
        installCount += 1
    }

    /// Clip below the keep-out and the labels; canvas (x, y down) → view (y up) with one flip at the root.
    private func place(_ layers: IncidentMarkerLayers, layout: MascotLayout) {
        let slot = IncidentMarker.frame(in: layout), art = layout.artFrame, k = art.width / 256
        clip.frame = slot
        layers.root.position = CGPoint(x: art.minX - slot.minX, y: art.maxY - slot.minY)
        layers.root.transform = CATransform3DMakeScale(k, -k, 1)
        clip.addSublayer(layers.root)
    }

    /// Installs what the driver says at `markerNow`: the static model values (hidden or suppressed), or the
    /// burst, the entry or ambient, on host time.
    static func play(_ layers: IncidentMarkerLayers, driver: IncidentMarkerDriver, tier: IncidentMarker.Tier,
                     markerNow: Date, hostNow: CFTimeInterval) {
        func host(_ date: Date) -> CFTimeInterval { hostNow + date.timeIntervalSince(markerNow) }
        guard let u = driver.u(at: markerNow), let motion = driver.motion(at: markerNow, tier: tier) else { return }
        switch motion {
        case .still:
            layers.apply(IncidentMarker.params(tier: tier, artSide: layers.artSide, motion: .still, spec: layers.spec))
        case .burst(_, let u0, let fading, let offsets, let blend):
            layers.install(.burst(start: host(driver.burst!.start), u0: u0, fading: fading, fadeOffsets: offsets, flames: blend),
                           now: hostNow, u: u)
        case .entry:
            layers.install(.entry(start: host(driver.entryStart!)), now: hostNow, u: u)
        case .ambient(_, let blend):
            layers.install(blend.map { .flameBlend($0) } ?? .ambient, now: hostNow, u: u)
        }
    }
}

extension IncidentMarkerLayerView {
    /// The live layer tree at fixed model values (`IncidentMarkerLayers.apply`), rendered into a panel-size
    /// alpha bitmap (rows top to bottom), clipped exactly as in the panel: the native mask for render-check.
    /// It reads model values, never presentation layers.
    static func alphaBitmap(tier: IncidentMarker.Tier, layout: MascotLayout, params: IncidentMarker.Params,
                            appearance: IncidentMarkerDrawing.Appearance, scale: CGFloat,
                            layers cached: IncidentMarkerLayers? = nil) -> (alpha: [UInt8], layers: IncidentMarkerLayers)? {
        let size = layout.panelSize
        let layers = cached ?? IncidentMarkerLayers(tier: tier, artSide: Double(layout.artSide), appearance: appearance, scale: scale)
        let container = CALayer(), clip = CALayer()
        container.bounds = CGRect(origin: .zero, size: size)
        let slot = IncidentMarker.frame(in: layout), art = layout.artFrame, k = art.width / 256
        clip.frame = slot
        clip.masksToBounds = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.root.removeFromSuperlayer()
        layers.root.position = CGPoint(x: art.minX - slot.minX, y: art.maxY - slot.minY)
        layers.root.transform = CATransform3DMakeScale(k, -k, 1)
        clip.addSublayer(layers.root)
        container.addSublayer(clip)
        CATransaction.commit()
        layers.apply(params)
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            container.render(in: context)
            return true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.root.removeFromSuperlayer()
        CATransaction.commit()
        guard ok else { return nil }
        return (stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }, layers)
    }
}

extension IncidentMarker {
    /// Every instant the native mask checks for one tier (#179, Test matrix, Native mask): the static
    /// frame; a new incident's burst and an entry at every 30 fps keyframe; one ambient loop at every
    /// 10 fps keyframe (every ambient phase: after a burst or an entry, ambient keyframes sit on the same
    /// 0.1 s grid); and, for the entry and the loop, the instant halfway between keyframes, as Core
    /// Animation interpolates it (each puff restarts at its own boundary, so a wrapping puff keeps its
    /// keyframe). The burst's midpoints and 60 samples/s of every mode are checked geometrically in unit
    /// tests (IncidentMarkerModelTests).
    static func maskSamples(tier: Tier, artSide: Double, spec: IncidentMarkerSpec = .standard) -> [Params] {
        let fps = spec.timing.fps, burst = spec.timing.burstMs / 1000, settle = spec.timing.settleMs / 1000
        let step = 1 / spec.ambient.fps, loop = spec.ambient.loopMs / 1000
        let all = Set(Layer.allCases)
        func run(_ motions: [Motion]) -> [Params] {
            let keys = motions.map { params(tier: tier, artSide: artSide, motion: $0, spec: spec) }
            let mids = zip(keys, keys.dropFirst()).map { a, b -> Params in
                var mid = Params.lerp(a, b, 0.5)
                mid.puffs = zip(zip(a.puffs, b.puffs), mid.puffs).map { pair, m in pair.1.cy > pair.0.cy + 1e-9 ? pair.0 : m }
                return mid
            }
            return keys + mids
        }
        let burstKeys = (0...Int(burst * fps)).map { Motion.burst(age: Double($0) / fps, u0: 0, fading: all) }
        let afterBurst = (0...Int((loop / step).rounded())).map { Motion.ambient(u: burst + Double($0) * step) }
        let entryKeys = (0...Int(settle * fps)).map { Motion.entry(age: Double($0) / fps) }
        return [params(tier: tier, artSide: artSide, motion: .still, spec: spec)]
            + burstKeys.map { params(tier: tier, artSide: artSide, motion: $0, spec: spec) } + run(afterBurst) + run(entryKeys)
    }
}
