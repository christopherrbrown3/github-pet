import AppKit
import GitHubPetCore
import QuartzCore

/// #179 QA: native incident-marker frames for flash checks, with no screen capture. The `incident-marker-frames`
/// action builds the app's own Core Animation tree (`IncidentMarkerLayers`), drives it with the app's own driver
/// and install path (`IncidentMarkerLayerView.play`, rebuilding the tree on a tier change as the live view does),
/// freezes layer time, and renders the presentation tree at fixed model times. Frames are written through the
/// runner's output directory; `step-NN-<label>-frames.json` lists every case for flash-check.swift (area, `--loop`)
/// and the 8 pt cell check.
///
/// The frames are Core Animation *sampled* at `fps` on model time, never the frames a display delivered: the
/// delivered desktop cadence is not measured here. Fixture-only: no model data, no source state, no settings.
/// Refused under the production bundle ID.
extension QAScenarioRunner {
    static let incidentFrameActions: [String: Action] = [
        "incident-marker-frames": Action(keys: IncidentMarkerFrames.Request.keys, validate: { c in
            _ = try IncidentMarkerFrames.Request(c)
        }) { c in
            guard let out = c.output else { return }
            try await IncidentMarkerFrames.export(try IncidentMarkerFrames.Request(c), stem: stem(c), out: out, into: c)
        },
    ]

    static let incidentFrameScenarios: [String: String] = [
        // The design's worst case (256 pt, light, critical), both skins, every timeline.
        "incident-marker-frames": #"""
        {"name": "incident-marker-frames", "steps": [
          {"action": "incident-marker-frames", "size": "256", "appearance": "light", "tier": "critical", "label": "frames"}]}
        """#,
    ]
}

@MainActor
enum IncidentMarkerFrames {
    typealias Tier = IncidentMarker.Tier
    typealias Appearance = IncidentMarkerDrawing.Appearance

    /// Panel backgrounds the composites sit on (the design's flash composites, render-incident-preview.swift).
    static let backgrounds: [Appearance: (Double, Double, Double)] = [.light: (0.925, 0.925, 0.925), .dark: (0.118, 0.118, 0.118)]
    static let helmetOffsets: [Double] = [0, 0.9, 2.1]
    static let preRoll = 0.5

    /// Test seam: the bundle the action runs in.
    nonisolated(unsafe) static var bundleIdentifier: () -> String? = { Bundle.main.bundleIdentifier }

    struct Request {
        static let keys: Set<String> = ["skin", "size", "appearance", "tier", "timeline", "fps", "scale", "layers"]
        static let timelines = ["loop", "join", "entry", "escalation"]
        var skins: [MascotSkin]
        var sizes: [Int]
        var appearances: [Appearance]
        var tiers: [Tier]
        var timelines: [String]
        var fps: Double
        /// Pixels per point; nil: the design's composites (2 below 256 pt, 1 at 256 pt).
        var scale: Double?
        var composite: Bool, markerOnly: Bool

        init(_ c: QAScenarioRunner.Context) throws {
            if bundleIdentifier() == LaunchOptions.productionBundleID {
                throw QAScenarioRunner.HarnessError(description: "incident-marker-frames is a dev hook; refused under the production bundle ID")
            }
            func pick(_ key: String, _ values: [String]) throws -> [String] {
                let value = try c.string(key, ["all"] + values, default: "all")
                return value == "all" ? values : [value]
            }
            skins = try pick("skin", MascotSkin.allCases.map(\.rawValue)).compactMap(MascotSkin.init(rawValue:))
            sizes = try pick("size", ["64", "128", "256"]).compactMap { Int($0) }
            appearances = try pick("appearance", ["light", "dark"]).compactMap(Appearance.init(rawValue:))
            tiers = try pick("tier", ["minor", "major", "critical"]).compactMap(Tier.init(rawValue:))
            timelines = try pick("timeline", Self.timelines)
            fps = try c.number("fps", 10...120, default: 30)
            scale = c.step.params["scale"] == nil ? nil : try c.number("scale", 1...2)
            let layers = try c.string("layers", ["composite", "marker", "both"], default: "composite")
            composite = layers != "marker"
            markerOnly = layers != "composite"
        }
    }

    /// One scripted timeline in marker-clock seconds from its first frame.
    struct Script {
        enum Event {
            /// The marker appears at `tier` (an incident already active: ambient, no burst).
            case show(Tier)
            /// A #11 incident event while shown: a new incident (`from` nil) or a rise from `from` to `to`.
            case rise(from: Tier?, to: Tier)
            /// A tier drop: no event, the tree is rebuilt for `to`.
            case drop(to: Tier)
            case suppress(Bool)
        }
        var name: String
        var timeline: String
        var tier: String
        var events: [(t: Double, event: Event)]
        var duration: Double
        var loop = false
        /// A held helmet frame (the loop seam needs a still mascot), else the helmet loop from `helmetOffset`.
        var helmetFrame: Int?
        var helmetOffset = 0.0
    }

    static func scripts(_ request: Request, tier: Tier, helmetFrames: Int, mascot: Bool, spec: IncidentMarkerSpec = .standard) -> [Script] {
        let burst = spec.timing.burstMs / 1000, settle = spec.timing.settleMs / 1000, loop = spec.ambient.loopMs / 1000
        let lead = IncidentMarkerDriver.burstLead
        var result: [Script] = []
        for timeline in request.timelines {
            switch timeline {
            case "loop":
                for frame in mascot ? Array(0..<helmetFrames) : [0] {
                    result.append(Script(name: mascot ? "loop-f\(frame)" : "loop", timeline: timeline, tier: tier.rawValue,
                                         events: [(0, .show(tier))], duration: loop, loop: true, helmetFrame: frame))
                }
            case "join":
                for offset in mascot ? helmetOffsets : [0] {
                    result.append(Script(name: mascot ? "join-h\(Int(offset * 1000))" : "join", timeline: timeline, tier: tier.rawValue,
                                         events: [(preRoll, .show(tier)), (preRoll, .rise(from: nil, to: tier))],
                                         duration: preRoll + lead + burst + 2 * loop, helmetOffset: offset))
                }
            case "entry":
                result.append(Script(name: "entry", timeline: timeline, tier: tier.rawValue,
                                     events: [(0, .suppress(true)), (0, .show(tier)), (preRoll, .suppress(false))],
                                     duration: preRoll + settle + 2 * loop))
            default:
                break
            }
        }
        return result
    }

    /// Off the 0.1 s keyframe grid throughout: minor ambient; minor → major; major → critical while that burst
    /// runs (interrupted, the flames blend); a drop back to major; a quick re-escalation to critical.
    static func escalation(spec: IncidentMarkerSpec = .standard) -> Script {
        let burst = spec.timing.burstMs / 1000, loop = spec.ambient.loopMs / 1000
        let last = 5.01
        return Script(name: "escalation", timeline: "escalation", tier: "minor-major-critical",
                      events: [(0, .show(.minor)), (1.37, .rise(from: .minor, to: .major)), (3.43, .rise(from: .major, to: .critical)),
                               (4.71, .drop(to: .major)), (last, .rise(from: .major, to: .critical))],
                      duration: last + IncidentMarkerDriver.burstLead + burst + loop)
    }

    // MARK: Export

    static func export(_ request: Request, stem: String, out: QAOutputDirectory, into context: QAScenarioRunner.Context) async throws {
        var cases: [[String: Any]] = []
        var frameCount = 0
        for skin in request.skins {
            guard let dir = LaunchOptions.builtInPackDirectory(for: skin),
                  case .success(let pack) = MascotPack.load(from: dir, expectedID: skin.rawValue, budget: .bundled) else {
                throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: \(skin.rawValue) pack did not load")
            }
            let helmet = try helmetLoop(pack)
            for size in request.sizes {
                let layout = MascotLayout(artSide: CGFloat(size), pack: pack)
                let scale = CGFloat(request.scale ?? (size >= 256 ? 1 : 2))
                for appearance in request.appearances {
                    for mascot in [true, false] where mascot ? request.composite : request.markerOnly {
                        var plans = request.tiers.flatMap { scripts(request, tier: $0, helmetFrames: helmet.images.count, mascot: mascot) }
                        if request.timelines.contains("escalation") { plans.append(escalation()) }
                        for script in plans {
                            let name = "\(skin.rawValue)-\(size)-\(appearance.rawValue)-\(script.tier)-\(script.name)\(mascot ? "" : "-marker")"
                            let prefix = "\(stem)-\(name)"
                            let frames = try render(script, layout: layout, scale: scale, appearance: appearance, fps: request.fps,
                                                    helmet: mascot ? helmet : nil) { index, png in
                                try out.write(try QAOutputDirectory.validatedPNG(png), name: String(format: "%@-f%04d.png", prefix, index))
                            }
                            frameCount += frames
                            cases.append(caseRecord(script, name: name, prefix: prefix, frames: frames, fps: request.fps, layout: layout,
                                                    scale: scale, skin: skin, size: size, appearance: appearance, mascot: mascot))
                            await Task.yield()
                        }
                    }
                }
            }
        }
        let spec = IncidentMarkerSpec.standard
        let manifest: [String: Any] = [
            "kind": "incident-marker-frames",
            "source": "native Core Animation presentation of IncidentMarkerLayers, installed by IncidentMarkerLayerView.play from "
                + "IncidentMarkerDriver, on a frozen layer clock (speed 0, timeOffset = sample time); rendered with CALayer.render(in:)",
            "cadence": [
                "sampled": "Core Animation presentation values at fixed model times k / fps from each case's start",
                "fps": request.fps,
                "delivered": "not measured: these are not the frames a display delivered. Core Animation interpolates linearly between "
                    + "the keyframes (ambient \(spec.ambient.fps) fps, burst and entry \(spec.timing.fps) fps); the desktop's delivered "
                    + "rate depends on the display, the window server and preferredFrameRateRange (a preference only).",
            ] as [String: Any],
            "flash": ["cellPt": 8, "designMaxFlashesPerS": 2, "wcagMaxFlashesPerS": 3,
                      "areaCheck": "flash-check.swift <dir of one case> <fps> <widthPt> <heightPt> [--loop when loop]",
                      "cellCheck": "scripts/incident-marker-flash-cells.swift <dir of one case> <fps> <pxPerPt> [--loop]; "
                          + "use the -marker cases (marker over the background, as the design probe): composites also flash with the helmet loop"]
                as [String: Any],
            "backgrounds": Dictionary(uniqueKeysWithValues: backgrounds.map { ($0.key.rawValue, [$0.value.0, $0.value.1, $0.value.2]) }),
            "composite": "opaque panel background, the marker clipped to IncidentMarker.frame(in:) as in the panel, then the helmet "
                + "loop (incident-idle) on top at the art frame; -marker cases have no mascot",
            "frames": frameCount,
            "cases": cases,
        ]
        context.notes = ["incidentMarkerFrames": ["cases": cases.count, "frames": frameCount, "manifest": "\(stem)-frames.json"]]
        try QAScenarioRunner.write(manifest, name: "\(stem)-frames.json", to: out)
        context.pngs.append("\(stem)-frames.json")
    }

    static func caseRecord(_ script: Script, name: String, prefix: String, frames: Int, fps: Double, layout: MascotLayout, scale: CGFloat,
                           skin: MascotSkin, size: Int, appearance: Appearance, mascot: Bool) -> [String: Any] {
        let events: [[String: Any]] = script.events.map { t, event in
            let text = switch event {
            case .show(let tier): "show \(tier.rawValue)"
            case .rise(let from, let to): "event \(from?.rawValue ?? "none") -> \(to.rawValue)"
            case .drop(let to): "drop to \(to.rawValue)"
            case .suppress(let on): on ? "suppressed" : "unsuppressed"
            }
            return ["t": t, "what": text]
        }
        var record: [String: Any] = [
            "name": name, "prefix": prefix + "-f", "frames": frames, "fps": fps, "loop": script.loop,
            "widthPt": Double(layout.panelSize.width), "heightPt": Double(layout.panelSize.height), "pxPerPt": Double(scale),
            // The art square's top left in frame pixels (rows from the top): where the design probe's cell grid starts.
            "artOriginPx": [Double(layout.artFrame.minX * scale), Double((layout.panelSize.height - layout.artFrame.maxY) * scale)],
            "skin": skin.rawValue, "size": size, "appearance": appearance.rawValue, "tier": script.tier,
            "timeline": script.timeline, "mascot": mascot, "events": events,
        ]
        if mascot { record["helmet"] = script.helmetFrame.map { "frame \($0) held" } ?? "loop from \(Int(script.helmetOffset * 1000)) ms" }
        return record
    }

    struct Helmet { var images: [CGImage]; var durations: [Double] }

    static func helmetLoop(_ pack: MascotPack) throws -> Helmet {
        guard let state = pack.manifest.states[MascotClipID.incidentIdle.rawValue], !state.frames.isEmpty else {
            throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: the pack has no incident-idle loop")
        }
        let images = try state.frames.map { path -> CGImage in
            guard let source = CGImageSourceCreateWithURL(pack.directory.appendingPathComponent(path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: cannot read \(path)")
            }
            return image
        }
        return Helmet(images: images, durations: state.durationMs.map { Double($0) / 1000 })
    }

    static func helmetImage(_ helmet: Helmet, at time: Double) -> CGImage {
        var t = time.truncatingRemainder(dividingBy: helmet.durations.reduce(0, +)), index = 0
        while index < helmet.images.count - 1, t >= helmet.durations[index] { t -= helmet.durations[index]; index += 1 }
        return helmet.images[index]
    }

    // MARK: Native sampling

    /// Presentation layers exist only for trees committed to a window: one transparent, click-through window
    /// far off screen holds the frozen host. Nothing is captured from the screen.
    private static let window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 256, height: 300), styleMask: [.borderless],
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

    /// An arbitrary host instant; layer time is frozen and set per sample.
    static let hostEpoch: CFTimeInterval = 1000
    static let markerEpoch = Date(timeIntervalSinceReferenceDate: 1000)

    /// Plays `script` through the driver and the live install path, then renders each sample k / fps. Returns
    /// the number of frames written.
    @discardableResult
    static func render(_ script: Script, layout: MascotLayout, scale: CGFloat, appearance: Appearance, fps: Double,
                       helmet: Helmet?, write: (Int, Data?) throws -> Void) throws -> Int {
        let size = layout.panelSize, artSide = Double(layout.artSide)
        let host = CALayer(), clip = CALayer()
        host.bounds = CGRect(origin: .zero, size: size)
        host.anchorPoint = .zero
        host.speed = 0
        clip.frame = IncidentMarker.frame(in: layout)
        clip.masksToBounds = true
        host.addSublayer(clip)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.contentView!.layer!.sublayers?.forEach { $0.removeFromSuperlayer() }
        window.contentView!.layer!.addSublayer(host)
        CATransaction.commit()
        defer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host.removeFromSuperlayer()
            CATransaction.commit()
        }

        var driver = IncidentMarkerDriver()
        var tier: Tier?, suppressed = false
        var layers: IncidentMarkerLayers?
        /// A state change at script time `t`, as the app makes it: the model recomputes the driver (and records
        /// an incident event, `rise`), then the live view rebuilds the tree on a tier change and plays once.
        func apply(at t: Double, rise: Tier?? = nil) {
            let markerNow = markerEpoch.addingTimeInterval(t), hostNow = hostEpoch + t
            driver.recompute(shown: tier != nil, visible: true, suppressed: suppressed, now: markerNow)
            driver.setTier(tier, now: markerNow)
            if let rise { driver.incidentEvent(fromTier: rise, now: markerNow) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if tier != layers?.tier {
                layers?.root.removeFromSuperlayer()
                layers = tier.map { tier in
                    let tree = IncidentMarkerLayers(tier: tier, artSide: artSide, appearance: appearance, scale: scale)
                    tree.layerTime = { time, _ in time }
                    let slot = clip.frame, art = layout.artFrame, k = art.width / 256
                    tree.root.position = CGPoint(x: art.minX - slot.minX, y: art.maxY - slot.minY)
                    tree.root.transform = CATransform3DMakeScale(k, -k, 1)
                    clip.addSublayer(tree.root)
                    return tree
                }
            }
            CATransaction.commit()
            if let layers, let tier {
                IncidentMarkerLayerView.play(layers, driver: driver, tier: tier, markerNow: markerNow, hostNow: hostNow)
            }
        }

        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: no bitmap context")
        }
        context.scaleBy(x: scale, y: scale)
        let background = backgrounds[appearance]!
        var pending = script.events[...]
        let count = Int((script.duration * fps).rounded(script.loop ? .toNearestOrAwayFromZero : .down))
        for k in 0..<count {
            let t = Double(k) / fps
            // Every event up to this sample at its own instant; events at one instant apply together.
            while let at = pending.first?.t, at <= t + 1e-9 {
                var rises: [Tier?] = []
                while let event = pending.first, abs(event.t - at) < 1e-9 {
                    pending.removeFirst()
                    switch event.event {
                    case .show(let shown): tier = shown
                    case .drop(let to): tier = to
                    case .suppress(let on): suppressed = on
                    case .rise(let from, let to): tier = to; rises.append(from)
                    }
                }
                if rises.isEmpty { apply(at: at) }
                for from in rises { apply(at: at, rise: .some(from)) }
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host.timeOffset = hostEpoch + t
            CATransaction.commit()
            CATransaction.flush()

            context.saveGState()
            context.setFillColor(CGColor(srgbRed: background.0, green: background.1, blue: background.2, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            guard let presentation = host.presentation() else {
                throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: no presentation layer at sample \(k)")
            }
            presentation.render(in: context)
            if let helmet {
                let image = script.helmetFrame.map { helmet.images[$0] } ?? helmetImage(helmet, at: script.helmetOffset + t)
                context.interpolationQuality = .high
                context.draw(image, in: layout.artFrame)
            }
            context.restoreGState()
            guard let image = context.makeImage() else { throw QAScenarioRunner.HarnessError(description: "incident-marker-frames: no image") }
            try write(k, png(image))
        }
        return count
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
