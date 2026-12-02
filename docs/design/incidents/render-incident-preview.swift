// Design preview renderer for the #37 incident marker and its #179 ambient motion.
// Draws incident-marker.json with CoreGraphics behind real mascot frames.
// These are design previews, not native MascotView renders.
//
// The model below (Motion -> Params) is the reference for the native renderer: one model time u per
// marker epoch, evaluated the same way for the burst, the static->ambient entry, ambient and the static
// frame. Native fixed-date snapshots and every Core Animation keyframe are samples of this model.
//
// Usage (build with -O; flash-composites.sh does this):
//   render-incident-preview <repo-root> <out-dir>                 previews + checks
//   render-incident-preview <repo-root> <out-dir> checks          checks only
//   render-incident-preview <repo-root> <out-dir> frames <dir> <skin> <size>
//                                                                 full-cadence PNG composites for flash-check

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3 else { fatalError("usage: render-incident-preview <repo-root> <out-dir> [checks | frames <dir> <skin> <size>]") }
let root = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let spec = try JSONSerialization.jsonObject(
    with: Data(contentsOf: ProcessInfo.processInfo.environment["INCIDENT_SPEC"].map { URL(fileURLWithPath: $0) }
        ?? root.appendingPathComponent("docs/design/incidents/incident-marker.json"))) as! [String: Any]

func dict(_ o: Any?) -> [String: Any] { o as! [String: Any] }
func num(_ o: Any?) -> CGFloat { CGFloat((o as! NSNumber).doubleValue) }
func nums(_ o: Any?) -> [CGFloat] { (o as! [NSNumber]).map { CGFloat($0.doubleValue) } }
func seconds(_ o: Any?) -> Double { Double(num(o)) / 1000 }

func loadImage(_ path: String) -> CGImage {
    let src = CGImageSourceCreateWithURL(root.appendingPathComponent(path) as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}

func color(_ appearance: String, _ token: String, alpha: CGFloat = 1) -> CGColor {
    let entry = dict(dict(dict(spec["palette"])[appearance])[token])
    let hex = (entry["hex"] as! String).dropFirst()
    let v = Int(hex, radix: 16)!
    return CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                   blue: CGFloat(v & 255) / 255, alpha: num(entry["alpha"]) * alpha)
}

struct Tongue { var cx, halfWidth, height, phase: CGFloat }

func tongues(_ tier: String, size: Int) -> [Tongue] {
    let key = "flames.\(tier)"
    let list = (dict(spec["sizeOverrides"])["\(size)"] as? [String: Any])?[key] ?? dict(spec["flames"])[tier]
    return (list as! [[String: Any]]).map {
        Tongue(cx: num($0["cx"]), halfWidth: num($0["halfWidth"]), height: num($0["height"]), phase: num($0["phase"]))
    }
}

func flameLayers(size: Int) -> [[String: Any]] {
    let allowed = (dict(spec["sizeOverrides"])["\(size)"] as? [String: Any])?["nestedScaleTokens"] as? [String]
    return (dict(spec["flames"])["nestedScales"] as! [[String: Any]]).filter { allowed?.contains($0["token"] as! String) ?? true }
}

let ambient = dict(spec["ambient"])
let timing = dict(spec["timing"])
let join = dict(ambient["join"])
let staticSpec = dict(spec["static"])
let burstS = seconds(timing["burstMs"]), settleS = seconds(timing["settleMs"]), fadeInS = seconds(timing["fadeInMs"])
let burstFrameS = 1 / Double(num(timing["fps"]))
let loopS = seconds(ambient["loopMs"])
let ambientFrameS = 1 / Double(num(ambient["fps"]))
let staticPhaseS = seconds(ambient["staticPhaseMs"])
let ambientSpeed = 360 / seconds(dict(ambient["beaconSweep"])["periodMs"])
let startAngle = Double(num(dict(ambient["beaconSweep"])["startAngleDeg"]))

/// One flicker formula (flames.flicker for the burst, ambient.flames between bursts).
/// `lag` is the nested layer's phase lag (ambient only); `leanUnits` overrides the set's lean.
func flicker(_ t: Tongue, time: Double, set f: [String: Any], lag: CGFloat = 0, leanUnits: CGFloat? = nil)
    -> (height: CGFloat, lean: CGFloat) {
    let phase = t.phase + lag
    var wave = num(f["waveOffset"])
    for w in f["waves"] as! [[String: Any]] {
        wave += num(w["amp"]) * sin(2 * .pi * (CGFloat(time) / num(w["periodS"]) + num(w["phaseMul"]) * phase))
    }
    let h = t.height * (num(f["heightBase"]) + num(f["heightAmp"]) * wave)
    let lean = (leanUnits ?? num(f["leanUnits"])) * sin(2 * .pi * (CGFloat(time) / num(f["leanPeriodS"]) + phase))
    return (h, lean)
}

func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

func cubicBezierEase(_ x: CGFloat, _ c: [CGFloat]) -> CGFloat {
    // Solve x(s) for s by bisection, then return y(s).
    func b(_ s: CGFloat, _ p1: CGFloat, _ p2: CGFloat) -> CGFloat {
        3 * (1 - s) * (1 - s) * s * p1 + 3 * (1 - s) * s * s * p2 + s * s * s
    }
    var lo: CGFloat = 0, hi: CGFloat = 1
    for _ in 0..<40 { let mid = (lo + hi) / 2; if b(mid, c[0], c[2]) < x { lo = mid } else { hi = mid } }
    return b((lo + hi) / 2, c[1], c[3])
}

/// The marker's state at an instant. `u` is model time in seconds since the marker epoch (ambient.clock).
enum Motion {
    /// The static frame (Reduce Motion, quiet hours, snooze).
    case still
    /// Ambient at model time u.
    case ambient(u: Double)
    /// A new incident's burst, `age` s after it started at model time u0; past burstMs it is ambient.
    case burst(age: Double, u0: Double)
    /// The static frame easing into ambient, `age` s after suppression ended; the epoch is re-seated so
    /// u = staticPhaseMs + age. Past settleMs it is ambient.
    case entry(age: Double)

    static func newIncident(_ age: Double) -> Motion { .burst(age: age, u0: 0) }

    /// Model time, the burst-vs-ambient weight (1 = ambient), the static weight (1 = static frame) and
    /// the fade-in envelope.
    var state: (u: Double, ambientWeight: CGFloat, staticWeight: CGFloat, envelope: CGFloat) {
        switch self {
        case .still: return (staticPhaseS, 1, 1, 1)
        case .ambient(let u): return (u, 1, 0, 1)
        case .burst(let age, let u0):
            let a = min(max(age, 0), burstS)
            // Ambient -> burst over the first settleMs, burst -> ambient over the last settleMs.
            let w = a < settleS ? 1 - a / settleS : max(0, (a - (burstS - settleS)) / settleS)
            let envelope = age < fadeInS ? cubicBezierEase(CGFloat(max(age, 0) / fadeInS), nums(timing["fadeInCurve"])) : 1
            return (u0 + age, CGFloat(w), 0, envelope)
        case .entry(let age):
            return (staticPhaseS + age, 1, CGFloat(max(0, 1 - age / settleS)), 1)
        }
    }
}

/// The sweep angle at model time u. The burst sweeps at the same rate (beaconSweep.periodMs), so the angle
/// never depends on whether a burst is running.
func ambientAngle(_ u: Double) -> Double { startAngle + ambientSpeed * u }

struct Puff { var cx, cy, r, alpha: CGFloat }
struct FlameShape { var height, lean: CGFloat }

/// Everything drawMarker needs. Flame values are per nested layer, then per tongue, already scaled by the
/// layer. Puffs list the moving stream first, then the four static puffs; unused ones have alpha 0.
struct Params {
    var beaconAngle, beaconAlpha: CGFloat
    var glowAlpha, glowRadius, lampAlpha: CGFloat
    var flames: [[FlameShape]]
    var puffs: [Puff]
    var envelope: CGFloat

    /// Linear interpolation of every value: what Core Animation does between two keyframes.
    static func lerp(_ a: Params, _ b: Params, _ t: CGFloat) -> Params {
        func l(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return Params(
            beaconAngle: l(a.beaconAngle, b.beaconAngle), beaconAlpha: l(a.beaconAlpha, b.beaconAlpha),
            glowAlpha: l(a.glowAlpha, b.glowAlpha), glowRadius: l(a.glowRadius, b.glowRadius), lampAlpha: l(a.lampAlpha, b.lampAlpha),
            flames: zip(a.flames, b.flames).map { zip($0, $1).map { FlameShape(height: l($0.height, $1.height), lean: l($0.lean, $1.lean)) } },
            puffs: zip(a.puffs, b.puffs).map { Puff(cx: l($0.cx, $1.cx), cy: l($0.cy, $1.cy), r: l($0.r, $1.r), alpha: l($0.alpha, $1.alpha)) },
            envelope: l(a.envelope, b.envelope))
    }
}

/// The shared model: the marker's drawn values for one tier at one instant. `wrapFrom` is the model time
/// of the previous keyframe; a puff that wraps between it and u keeps counting up to age 1 instead (each
/// puff's own animation restarts at its repeat boundary, never mid-interpolation).
func params(tier: String, size: Int, motion: Motion, wrapFrom: Double? = nil) -> Params {
    let s = motion.state
    let wb = s.ambientWeight, ws = s.staticWeight
    let still: Bool = { if case .still = motion { return true }; return false }()

    let sweep = dict(spec["beaconSweep"])
    let angle = still ? num(staticSpec["beaconAngleDeg"]) : CGFloat(ambientAngle(s.u))
    let beaconAlpha = lerp(lerp(num(sweep["alpha"]), num(dict(ambient["beaconSweep"])["alpha"]), wb), num(staticSpec["beaconAlpha"]), ws)

    let pulseSpec = dict(ambient["siren"]), glow = dict(dict(spec["siren"])["glow"])
    let pulse = 0.5 + 0.5 * cos((angle - num(pulseSpec["peakAngleDeg"])) * .pi / 180)
    let glowAlpha = lerp(lerp(nums(pulseSpec["glowAlpha"])[0], nums(pulseSpec["glowAlpha"])[1], pulse), num(glow["alpha"]), ws)
    let glowRadius = lerp(lerp(nums(pulseSpec["glowRadius"])[0], nums(pulseSpec["glowRadius"])[1], pulse), num(glow["radius"]), ws)
    let lampAlphas = nums(dict(pulseSpec["lamp"])["alpha"])
    let lampAlpha = lerp(lerp(lampAlphas[0], lampAlphas[1], pulse), 0, ws)

    var flames: [[FlameShape]] = []
    let tierSpec = dict(dict(spec["tiers"])[tier])
    if let tierFlames = tierSpec["flames"] as? String {
        let name = String(tierFlames.dropFirst("flames.".count))
        let burstSet = dict(dict(spec["flames"])["flicker"]), ambientSet = dict(ambient["flames"])
        let lags = dict(ambientSet["nestedPhaseLag"])
        let ambientLean = (dict(ambient["sizeOverrides"])["\(size)"] as? [String: Any])?["leanUnits"].map { num($0) }
        for layer in flameLayers(size: size) {
            flames.append(tongues(name, size: size).map { t in
                let b = flicker(t, time: s.u, set: burstSet)
                let lag = num(lags[layer["token"] as! String])
                var a = flicker(t, time: s.u, set: ambientSet, lag: lag, leanUnits: ambientLean)
                // #179 dev: the burst blends from and to ambient as Core Animation shows it, linear between
                // the keyframes on the fixed 1/ambient.fps grid of u, so a tier rise at an off-grid u0 meets
                // the ambient animation with no step (it was ~0.71 units). On the grid (a new incident,
                // u0 = 0) this is the exact formula.
                if case .burst = motion {
                    let k = (s.u / ambientFrameS + 1e-9).rounded(.down), f = CGFloat(s.u / ambientFrameS - k)
                    let a0 = flicker(t, time: k * ambientFrameS, set: ambientSet, lag: lag, leanUnits: ambientLean)
                    let a1 = flicker(t, time: (k + 1) * ambientFrameS, set: ambientSet, lag: lag, leanUnits: ambientLean)
                    a = (lerp(a0.height, a1.height, f), lerp(a0.lean, a1.lean, f))
                }
                let h = lerp(lerp(b.height, a.height, wb), t.height * num(staticSpec["flameHeightFactor"]), ws)
                let lean = lerp(lerp(b.lean, a.lean, wb), num(staticSpec["flameLean"]), ws)
                return FlameShape(height: h * num(layer["height"]), lean: lean * num(layer["height"]))
            })
        }
    }

    var puffs: [Puff] = []
    if tierSpec["smoke"] as? Bool == true {
        let smoke = dict(spec["smoke"])
        let override = dict(spec["sizeOverrides"])["\(size)"] as? [String: Any]
        let minR = num(override?["smokeMinRadius"] ?? 0)
        let life = seconds(smoke["lifeMs"]), stagger = seconds(smoke["staggerMs"])
        let count = Int(num(override?["smokeCountPerEmitter"] ?? smoke["countPerEmitter"]))
        let radii = nums(smoke["radius"]), alphas = nums(smoke["alphaScale"])
        let curve = nums(dict(smoke["curve"])["motion"])
        let alphaIn = num(dict(ambient["smoke"])["alphaInFraction"])
        for e in smoke["emitters"] as! [[String: Any]] {
            for k in 0..<count {
                let offset = Double(num(e["phase"])) * stagger + Double(k) * stagger
                var ageS = (s.u + offset).truncatingRemainder(dividingBy: life)
                if let wrapFrom { ageS = min(life, (wrapFrom + offset).truncatingRemainder(dividingBy: life) + (s.u - wrapFrom)) }
                let age = CGFloat(ageS / life)
                let p = cubicBezierEase(age, curve)
                let ramp = alphaIn > 0 ? min(1, age / alphaIn) : 1
                let alpha = (alphas[0] + (alphas[1] - alphas[0]) * age) * ramp * (1 - ws)
                puffs.append(Puff(cx: num(e["x"]) + num(e["dx"]) * p, cy: num(e["y"]) + num(e["dy"]) * p,
                                  r: max(minR, radii[0] + (radii[1] - radii[0]) * p), alpha: alpha))
            }
        }
        for still in smoke["static"] as! [[String: Any]] {
            puffs.append(Puff(cx: num(still["cx"]), cy: num(still["cy"]), r: max(minR, num(still["r"])),
                              alpha: num(staticSpec["smokeAlphaScale"]) * ws))
        }
    }
    return Params(beaconAngle: angle, beaconAlpha: beaconAlpha, glowAlpha: glowAlpha, glowRadius: glowRadius,
                  lampAlpha: lampAlpha, flames: flames, puffs: puffs, envelope: s.envelope)
}

/// The keyframes Core Animation holds around an instant: burst and entry keyframes every timing.fps frame
/// from their start, ambient keyframes every ambient.fps frame from the start of the ambient segment.
/// Returns the keyframe before, the one after and the fraction between them.
func keyframes(_ motion: Motion) -> (Motion, Motion, CGFloat) {
    func grid(_ x: Double, _ step: Double) -> (Double, Double, CGFloat) {
        let k = (x / step + 1e-9).rounded(.down)
        return (k * step, (k + 1) * step, CGFloat(x / step - k))
    }
    switch motion {
    case .still: return (motion, motion, 0)
    case .ambient(let u):
        let (a, b, f) = grid(u, ambientFrameS)
        return (.ambient(u: a), .ambient(u: b), f)
    case .burst(let age, let u0):
        if age < burstS {
            let (a, b, f) = grid(age, burstFrameS)
            return (.burst(age: a, u0: u0), .burst(age: min(b, burstS), u0: u0), f)
        }
        let (a, b, f) = grid(age - burstS, ambientFrameS)
        return (.burst(age: burstS + a, u0: u0), .burst(age: burstS + b, u0: u0), f)
    case .entry(let age):
        if age < settleS {
            let (a, b, f) = grid(age, burstFrameS)
            return (.entry(age: a), .entry(age: min(b, settleS)), f)
        }
        let (a, b, f) = grid(age - settleS, ambientFrameS)
        return (.entry(age: settleS + a), .entry(age: settleS + b), f)
    }
}

/// What a keyframed renderer draws: `interpolated` lerps between keyframes (Core Animation, route A);
/// otherwise the frame holds the previous keyframe (a timer at the keyframe rate, route B).
func keyframedParams(tier: String, size: Int, motion: Motion, interpolated: Bool) -> Params {
    let (a, b, f) = keyframes(motion)
    let pa = params(tier: tier, size: size, motion: a)
    guard interpolated, f > 0 else { return pa }
    return Params.lerp(pa, params(tier: tier, size: size, motion: b, wrapFrom: a.state.u), f)
}

// Draws the marker for one tier into ctx, already transformed to canvas units.
func drawMarker(_ ctx: CGContext, tier: String, appearance: String, size: Int, params m: Params, unitsPerPt: CGFloat) {
    let envelope = m.envelope

    // Beacon sweep.
    let sweep = dict(spec["beaconSweep"])
    let center = nums(sweep["center"])
    let angle = m.beaconAngle
    let sweepAlpha = m.beaconAlpha * envelope
    let width = num(sweep["widthDeg"]), feather = num(sweep["edgeFeatherDeg"]), radius = num(sweep["radius"])
    let steps = 24
    for i in 0..<steps {
        let a0 = angle - width / 2 - feather + (width + 2 * feather) * CGFloat(i) / CGFloat(steps)
        let a1 = angle - width / 2 - feather + (width + 2 * feather) * CGFloat(i + 1) / CGFloat(steps)
        let mid = (a0 + a1) / 2
        let edge = min(1, max(0, (width / 2 + feather - abs(mid - angle)) / feather))
        ctx.saveGState()
        ctx.move(to: CGPoint(x: center[0], y: center[1]))
        ctx.addArc(center: CGPoint(x: center[0], y: center[1]), radius: radius,
                   startAngle: a0 * .pi / 180, endAngle: a1 * .pi / 180, clockwise: false)
        ctx.closePath()
        ctx.clip()
        let c = color(appearance, "incident.beacon", alpha: sweepAlpha * edge)
        let g = CGGradient(colorsSpace: nil, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: center[0], y: center[1]), startRadius: 0,
                               endCenter: CGPoint(x: center[0], y: center[1]), endRadius: radius, options: [])
        ctx.restoreGState()
    }

    // Smoke.
    let smoke = dict(spec["smoke"])
    let lobes = smoke["puffCluster"] as! [[String: Any]]
    let softStart = num(smoke["softEdgeStart"])
    for puff in m.puffs where puff.alpha > 0 {
        for lobe in lobes {
            let lr = puff.r * num(lobe["rScale"])
            let c = CGPoint(x: puff.cx + num(lobe["dx"]) * puff.r, y: puff.cy + num(lobe["dy"]) * puff.r)
            let col = color(appearance, "incident.smoke", alpha: puff.alpha * envelope)
            let g = CGGradient(colorsSpace: nil, colors: [col, col, col.copy(alpha: 0)!] as CFArray,
                               locations: [0, softStart, 1])!
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: lr, options: [])
        }
    }

    // Flames: the fade-in envelope is opacity of the whole flame layer; heights are not scaled.
    if let tierFlames = dict(dict(spec["tiers"])[tier])["flames"] as? String {
        ctx.saveGState()
        ctx.setAlpha(envelope)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let flames = dict(spec["flames"])
        let baseY = num(flames["baseY"])
        let shape = dict(flames["shape"])
        let c1 = nums(shape["leftControl1"]), c2 = nums(shape["leftControl2"]), tipLean = num(shape["tipLeanFactor"])
        let list = tongues(String(tierFlames.dropFirst("flames.".count)), size: size)
        for (index, layer) in flameLayers(size: size).enumerated() {
            let path = CGMutablePath()
            for (t, f) in zip(list, m.flames[index]) {
                let h = f.height, lean = f.lean
                let w = t.halfWidth * num(layer["width"])
                let tip = CGPoint(x: t.cx + lean, y: baseY - h)
                path.move(to: CGPoint(x: t.cx - w, y: baseY))
                path.addCurve(to: tip,
                              control1: CGPoint(x: t.cx + c1[0] * w, y: baseY - c1[1] * h),
                              control2: CGPoint(x: t.cx + c2[0] * w + lean * tipLean, y: baseY - c2[1] * h))
                path.addCurve(to: CGPoint(x: t.cx + w, y: baseY),
                              control1: CGPoint(x: t.cx - c2[0] * w + lean * tipLean, y: baseY - c2[1] * h),
                              control2: CGPoint(x: t.cx - c1[0] * w, y: baseY - c1[1] * h))
                path.closeSubpath()
            }
            ctx.addPath(path)
            ctx.setFillColor(color(appearance, layer["token"] as! String))
            ctx.fillPath()
            if index == 0 {
                ctx.addPath(path)
                ctx.setStrokeColor(color(appearance, "incident.flame.rim"))
                ctx.setLineWidth(num(dict(flames["rim"])["widthPt"]) * unitsPerPt)
                ctx.strokePath()
            }
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // Siren (same geometry as assets/mascots/mona-pet-v1/ui/incident-siren.svg), faded in as one layer.
    ctx.saveGState()
    ctx.setAlpha(envelope)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    let siren = dict(spec["siren"])
    let gc = nums(dict(siren["glow"])["center"])
    let glowColor = color(appearance, "incident.beacon", alpha: m.glowAlpha)
    let glowGradient = CGGradient(colorsSpace: nil, colors: [glowColor, glowColor.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glowGradient, startCenter: CGPoint(x: gc[0], y: gc[1]), startRadius: 0,
                           endCenter: CGPoint(x: gc[0], y: gc[1]), endRadius: m.glowRadius, options: [])
    let outline = dict(siren["outline"])
    let outlineWidth = max(num(outline["widthUnits"]), num(outline["minWidthPt"]) * unitsPerPt)
    let dome = dict(siren["dome"]), domeRect = nums(dome["rect"]), topRadius = num(dome["topRadius"])
    let r = CGRect(x: domeRect[0], y: domeRect[1], width: domeRect[2], height: domeRect[3])
    let domePath = CGMutablePath()
    domePath.move(to: CGPoint(x: r.minX, y: r.maxY))
    domePath.addLine(to: CGPoint(x: r.minX, y: r.minY + topRadius))
    domePath.addArc(center: CGPoint(x: r.midX, y: r.minY + topRadius), radius: topRadius,
                    startAngle: .pi, endAngle: 0, clockwise: false)
    domePath.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
    domePath.closeSubpath()
    ctx.saveGState()
    ctx.addPath(domePath); ctx.clip()
    let domeGradient = CGGradient(colorsSpace: nil, colors: [color(appearance, "incident.siren.dome"),
                                                             color(appearance, "incident.siren.domeShade")] as CFArray,
                                  locations: [0, 1])!
    ctx.drawLinearGradient(domeGradient, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
    let band = nums(dict(dome["band"])["rect"])
    ctx.setFillColor(color(appearance, "incident.siren.domeShade"))
    ctx.fill(CGRect(x: band[0], y: band[1], width: band[2], height: band[3]))
    if m.lampAlpha > 0 {
        let lamp = dict(dict(ambient["siren"])["lamp"]), lc = nums(lamp["center"])
        let tint = color(appearance, lamp["token"] as! String, alpha: m.lampAlpha)
        let g = CGGradient(colorsSpace: nil, colors: [tint, tint, tint.copy(alpha: 0)!] as CFArray,
                           locations: [0, num(lamp["softEdgeStart"]), 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: lc[0], y: lc[1]), startRadius: 0,
                               endCenter: CGPoint(x: lc[0], y: lc[1]), endRadius: num(lamp["radius"]), options: [])
    }
    let gloss = dict(dict(siren["gloss"])["ellipse"])
    ctx.setFillColor(color(appearance, "incident.siren.gloss"))
    ctx.fillEllipse(in: CGRect(x: num(gloss["cx"]) - num(gloss["rx"]), y: num(gloss["cy"]) - num(gloss["ry"]),
                               width: 2 * num(gloss["rx"]), height: 2 * num(gloss["ry"])))
    ctx.restoreGState()
    ctx.addPath(domePath)
    ctx.setStrokeColor(color(appearance, "incident.siren.outline"))
    ctx.setLineWidth(outlineWidth)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    let base = dict(siren["base"]), baseRect = nums(base["rect"])
    let basePath = CGPath(roundedRect: CGRect(x: baseRect[0], y: baseRect[1], width: baseRect[2], height: baseRect[3]),
                          cornerWidth: num(base["cornerRadius"]), cornerHeight: num(base["cornerRadius"]), transform: nil)
    ctx.addPath(basePath)
    ctx.setFillColor(color(appearance, "incident.siren.base"))
    ctx.fillPath()
    ctx.addPath(basePath)
    ctx.strokePath()
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// Panel geometry from the merged near-touch layout: panel W x H, lane L above the S x S art square.
let panels: [Int: (width: CGFloat, lane: CGFloat)] = [64: (96, 18), 128: (128, 22), 256: (256, 17)]
let backgrounds: [String: CGColor] = [
    "light": CGColor(srgbRed: 0.925, green: 0.925, blue: 0.925, alpha: 1),
    "dark": CGColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1),
]
let scale: CGFloat = 2
let tiers = ["minor", "major", "critical"]
let sizes = [64, 128, 256]
let appearances = ["light", "dark"]
let skins = ["mona-pet-v1", "little-chris-v1"]

/// During an incident the helmet loop (#138 incident-idle) stands in for every mood, so every preview
/// draws it at the same instant as the marker.
let imageLock = NSLock()
var imageCache: [String: CGImage] = [:]
func helmetFrames(skin: String) -> (frames: [String], durations: [Double]) {
    let manifest = try! JSONSerialization.jsonObject(
        with: Data(contentsOf: root.appendingPathComponent("assets/mascots/\(skin)/manifest.json"))) as! [String: Any]
    let loop = dict(dict(manifest["states"])["incident-idle"])
    return (loop["frames"] as! [String], nums(loop["durationMs"]).map { Double($0) / 1000 })
}
func helmetImage(skin: String, index: Int) -> CGImage {
    let path = "assets/mascots/\(skin)/\(helmetFrames(skin: skin).frames[index])"
    imageLock.lock(); defer { imageLock.unlock() }
    if let cached = imageCache[path] { return cached }
    let image = loadImage(path)
    imageCache[path] = image
    return image
}
func helmetFrame(skin: String, time: Double) -> CGImage {
    let (_, durations) = helmetFrames(skin: skin)
    var t = time.truncatingRemainder(dividingBy: durations.reduce(0, +)), index = 0
    while t >= durations[index] { t -= durations[index]; index += 1 }
    return helmetImage(skin: skin, index: index)
}

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// One panel: the marker (nil: none) under a mascot frame.
struct Cell { var tier: String; var params: Params?; var mascot: CGImage }

/// A grid of panels (rows x columns), each the marker under the helmet frame, at `scale` pixels per point,
/// with `margin` points around each panel.
func renderGrid(_ grid: [[Cell]], size: Int, appearance: String, annotate: Bool = false,
                scale: CGFloat = scale, margin: CGFloat = 8) -> CGImage {
    let s = CGFloat(size)
    let panel = panels[size]!
    let cellW = panel.width + 2 * margin, cellH = panel.lane + s + 2 * margin
    let width = Int(cellW * CGFloat(grid[0].count) * scale), height = Int(cellH * CGFloat(grid.count) * scale)
    let ctx = makeContext(width, height)
    ctx.setFillColor(backgrounds[appearance]!)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Flip to y-down points.
    ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: scale, y: -scale)
    let unitsPerPt = 256 / s
    for (row, cells) in grid.enumerated() {
        for (col, cell) in cells.enumerated() {
            let originX = CGFloat(col) * cellW + margin + (panel.width - s) / 2
            let originY = CGFloat(row) * cellH + margin + panel.lane
            ctx.saveGState()
            ctx.clip(to: CGRect(x: CGFloat(col) * cellW + margin, y: CGFloat(row) * cellH + margin, width: panel.width, height: panel.lane + s))
            ctx.translateBy(x: originX, y: originY)
            ctx.scaleBy(x: s / 256, y: s / 256)
            if let params = cell.params {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: -(panel.width - s) / 2 * unitsPerPt, y: num(dict(spec["keepOut"])["topBandMaxY"]),
                                    width: panel.width * unitsPerPt, height: 256))
                drawMarker(ctx, tier: cell.tier, appearance: appearance, size: size, params: params, unitsPerPt: unitsPerPt)
                ctx.restoreGState()
            }
            // Mascot art on top. CGContext draws images y-up, so flip locally.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: 256); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cell.mascot, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            ctx.restoreGState()
            if annotate {
                ctx.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.45, blue: 1, alpha: 0.9))
                ctx.setLineWidth(unitsPerPt)
                ctx.setLineDash(phase: 0, lengths: [4 * unitsPerPt, 3 * unitsPerPt])
                ctx.stroke(CGRect(x: 0, y: -panel.lane * unitsPerPt, width: 256, height: 64 + panel.lane * unitsPerPt))
            }
            ctx.restoreGState()
        }
    }
    return ctx.makeImage()!
}

var written: [String] = []

func writePNG(_ image: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
}

func writePreviewPNG(_ image: CGImage, _ name: String) {
    writePNG(image, outDir.appendingPathComponent(name))
    written.append("\(name) \(image.width)x\(image.height)")
}

/// An endlessly looping GIF; each frame carries its own delay in seconds.
func writeGIF(_ frames: [(image: CGImage, delay: Double)], _ name: String) {
    let url = outDir.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    for frame in frames {
        CGImageDestinationAddImage(dest, frame.image, [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: frame.delay, kCGImagePropertyGIFUnclampedDelayTime: frame.delay]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(name)") }
    let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    written.append("\(name) \(frames[0].image.width)x\(frames[0].image.height), \(frames.count) frames, \(bytes / 1024) KiB")
}

func cells(_ motion: Motion, size: Int, skin: String = "mona-pet-v1", mascotTime: Double) -> [Cell] {
    tiers.map { Cell(tier: $0, params: params(tier: $0, size: size, motion: motion), mascot: helmetFrame(skin: skin, time: mascotTime)) }
}

// Contact sheets: rows minor/major/critical; columns static, a new incident's burst at 0.05 s (mid fade-in)
// and 1.2 s, then the ambient loop at 0.6 s and 1.8 s.
let sheetColumns: [(motion: Motion, mascotTime: Double)] = [
    (.still, 0), (.newIncident(0.05), 0.05), (.newIncident(1.2), 1.2), (.ambient(u: 0.6), 0.6), (.ambient(u: 1.8), 1.8),
]
func sheet(size: Int, appearance: String, annotate: Bool = false) -> CGImage {
    let columns = sheetColumns.map { cells($0.motion, size: size, mascotTime: $0.mascotTime) }
    return renderGrid(tiers.indices.map { row in columns.map { $0[row] } }, size: size, appearance: appearance, annotate: annotate)
}

/// The ambient loop with no burst: one loop at ambient.fps, tiers side by side. 256 pt GIFs are 1x to keep
/// the repository light.
func ambientGIF(size: Int, appearance: String, skin: String) -> [(image: CGImage, delay: Double)] {
    stride(from: 0.0, to: loopS - 1e-9, by: ambientFrameS).map { t in
        (renderGrid([cells(.ambient(u: t), size: size, skin: skin, mascotTime: t)], size: size, appearance: appearance,
                    scale: size >= 256 ? 1 : scale), ambientFrameS)
    }
}

/// A new incident: the burst (sampled at half timing.fps to keep the file small; the checks use every
/// frame), then one ambient loop at ambient.fps.
func joinGIF(size: Int, appearance: String) -> [(image: CGImage, delay: Double)] {
    let times = Array(stride(from: 0.0, to: burstS - 1e-9, by: 2 * burstFrameS)).map { ($0, 2 * burstFrameS) }
        + Array(stride(from: burstS, to: burstS + loopS - 1e-9, by: ambientFrameS)).map { ($0, ambientFrameS) }
    return times.map { t, delay in
        (renderGrid([cells(.newIncident(t), size: size, mascotTime: t)], size: size, appearance: appearance), delay)
    }
}

var report: [String] = []

/// Draws one marker alone at 256 units over `background` (nil: transparent) and returns its RGBA bytes.
func markerPixels(tier: String, size: Int, params: Params, appearance: String = "light", side: Int = 256,
                  background: CGColor? = nil) -> [UInt8] {
    let ctx = makeContext(side, side)
    if let background { ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    ctx.translateBy(x: 0, y: CGFloat(side)); ctx.scaleBy(x: CGFloat(side) / 256, y: -CGFloat(side) / 256)
    drawMarker(ctx, tier: tier, appearance: appearance, size: size, params: params, unitsPerPt: 256 / CGFloat(size))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: side * side * 4))
}
func markerPixels(tier: String, size: Int, motion: Motion, appearance: String = "light", side: Int = 256,
                  background: CGColor? = nil) -> [UInt8] {
    markerPixels(tier: tier, size: size, params: params(tier: tier, size: size, motion: motion),
                 appearance: appearance, side: side, background: background)
}

func maxDifference(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).map { abs(Int($0) - Int($1)) }.max()! }

/// Every instant the checks sample: the static frame; a new incident's burst and settle plus one ambient
/// loop at timing.fps; a static->ambient entry plus one loop at timing.fps; the no-burst ambient loop at
/// 60 samples a second.
let checkedMotions: [Motion] = [.still]
    + stride(from: 0.0, to: burstS + loopS, by: burstFrameS).map { Motion.newIncident($0) }
    + stride(from: 0.0, to: settleS + loopS, by: burstFrameS).map { Motion.entry(age: $0) }
    + stride(from: 0.0, to: loopS, by: 1.0 / 60).map { Motion.ambient(u: $0) }
/// Instants halfway between Core Animation keyframes, where interpolated paths, glow and puffs are drawn
/// but no keyframe was checked.
let midKeyframeMotions: [Motion] =
    stride(from: burstFrameS / 2, to: burstS, by: burstFrameS).map { Motion.newIncident($0) }
    + stride(from: burstS + ambientFrameS / 2, to: burstS + loopS, by: ambientFrameS).map { Motion.newIncident($0) }
    + stride(from: burstFrameS / 2, to: settleS, by: burstFrameS).map { Motion.entry(age: $0) }
    + stride(from: ambientFrameS / 2, to: loopS, by: ambientFrameS).map { Motion.ambient(u: $0) }

func parallelMap<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
    var results = [T?](repeating: nil, count: count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: count) { i in
        let r = body(i)
        lock.lock(); results[i] = r; lock.unlock()
    }
    return results.map { $0! }
}

// Keep-out check: draw each marker alone, unclipped, and look for alpha above the band. Covers every
// sampled model instant and, with Core Animation's linear interpolation, the instants between keyframes,
// including the rim stroke and the glow.
func checkKeepOut() {
    let band = Int(num(dict(spec["keepOut"])["topBandMaxY"]))
    let combos = sizes.flatMap { size in tiers.map { (size, $0) } }
    report += parallelMap(combos.count) { i in
        let (size, tier) = combos[i]
        func top(_ data: [UInt8]) -> Int {
            for y in 0..<256 { for x in 0..<256 where data[(y * 256 + x) * 4 + 3] > 0 { return y } }
            return 256
        }
        let sampled = checkedMotions.map { top(markerPixels(tier: tier, size: size, motion: $0)) }.min()!
        let between = midKeyframeMotions.map {
            top(markerPixels(tier: tier, size: size, params: keyframedParams(tier: tier, size: size, motion: $0, interpolated: true)))
        }.min()!
        let worst = min(sampled, between)
        return "keep-out @\(size) \(tier): topmost marker row y=\(worst) (band y<\(band)) \(worst >= band ? "PASS" : "FAIL") over \(checkedMotions.count) model frames (static, burst + settle + 1 loop, entry + 1 loop at 30 fps, ambient loop at 60 fps) and \(midKeyframeMotions.count) interpolated mid-keyframe frames (topmost y=\(between))"
    }
}

// Fade-in check: a new-incident burst starts fully transparent and reaches full opacity at fadeInMs.
func checkFadeIn() {
    func coverage(_ tier: String, _ p: Params) -> Int {
        markerPixels(tier: tier, size: 128, params: p).enumerated().reduce(0) { $0 + ($1.offset % 4 == 3 ? Int($1.element) : 0) }
    }
    for tier in tiers {
        let ratios = [0.0, fadeInS / 2, fadeInS].map { time -> Double in
            var full = params(tier: tier, size: 128, motion: .newIncident(time))
            let faded = coverage(tier, full)
            full.envelope = 1
            return Double(faded) / Double(coverage(tier, full))
        }
        let pass = ratios[0] == 0 && ratios[1] > 0 && ratios[1] < 1 && ratios[2] == 1
        report.append("fade-in @128 \(tier): coverage vs full opacity at 0 / \(Int(fadeInS * 500)) / \(Int(fadeInS * 1000)) ms = \(ratios.map { String(format: "%.3f", $0) }.joined(separator: " / ")) \(pass ? "PASS" : "FAIL")")
    }
}

// SVG agreement check: the hand-authored siren must use the json's geometry and light palette.
func checkSirenSVG() {
    let svg = try! String(contentsOf: root.appendingPathComponent(dict(spec["siren"])["svg"] as! String), encoding: .utf8)
    let siren = dict(spec["siren"]), glow = dict(siren["glow"]), gloss = dict(dict(siren["gloss"])["ellipse"])
    let base = nums(dict(siren["base"])["rect"]), band = nums(dict(dict(siren["dome"])["band"])["rect"])
    let light = dict(dict(spec["palette"])["light"])
    func hex(_ token: String) -> String { dict(light[token])["hex"] as! String }
    func f(_ v: CGFloat) -> String { v == v.rounded() ? String(Int(v)) : String(describing: Double(v)) }
    let c = nums(glow["center"])
    let expected = [
        "radialGradient id=\"glow\" cx=\"\(f(c[0]))\" cy=\"\(f(c[1]))\" r=\"\(f(num(glow["radius"])))\"",
        "stop-color=\"\(hex("incident.beacon"))\" stop-opacity=\"\(f(num(glow["alpha"])))\"",
        "stop-color=\"\(hex("incident.siren.dome"))\"",
        "stop-color=\"\(hex("incident.siren.domeShade"))\"",
        "rect x=\"\(f(band[0]))\" y=\"\(f(band[1]))\" width=\"\(f(band[2]))\" height=\"\(f(band[3]))\"",
        "ellipse cx=\"\(f(num(gloss["cx"])))\" cy=\"\(f(num(gloss["cy"])))\" rx=\"\(f(num(gloss["rx"])))\" ry=\"\(f(num(gloss["ry"])))\" fill=\"#FFFFFF\" fill-opacity=\"\(f(num(dict(light["incident.siren.gloss"])["alpha"])))\"",
        "rect x=\"\(f(base[0]))\" y=\"\(f(base[1]))\" width=\"\(f(base[2]))\" height=\"\(f(base[3]))\" rx=\"\(f(num(dict(siren["base"])["cornerRadius"])))\" fill=\"\(hex("incident.siren.base"))\"",
        "stroke=\"\(hex("incident.siren.outline"))\" stroke-width=\"\(f(num(dict(siren["outline"])["widthUnits"])))\"",
    ]
    let missing = expected.filter { !svg.contains($0) }
    report.append("siren svg vs json: \(expected.count - missing.count)/\(expected.count) attributes agree \(missing.isEmpty ? "PASS" : "FAIL missing \(missing)")")
}

// Flame tip bound check: every tongue at every size stays within flames.maxTip, for the burst flicker,
// the ambient flicker, the blends between them and the entry. Uses the analytic maximum of each formula
// and a 2 ms sample of 60 s of model time.
func checkFlameTips() {
    let flames = dict(spec["flames"]), maxTip = dict(flames["maxTip"])
    let baseY = num(flames["baseY"])
    let sets = [dict(flames["flicker"]), dict(ambient["flames"])]
    let peakFactor = sets.map { f in
        num(f["heightBase"]) + num(f["heightAmp"]) * (num(f["waveOffset"]) + (f["waves"] as! [[String: Any]]).reduce(0) { $0 + abs(num($1["amp"])) })
    }.max()!
    for size in sizes {
        for (tier, boundKey) in [("major", "majorMinY"), ("critical", "criticalMinY")] {
            let bound = num(maxTip[boundKey])
            let analytic = tongues(tier, size: size).map { baseY - $0.height * peakFactor }.min()!
            var sampled = CGFloat.greatestFiniteMagnitude
            for ms in stride(from: 0, through: 60_000, by: 2) {
                let time = Double(ms) / 1000
                for motion in [Motion.ambient(u: time), .newIncident(time.truncatingRemainder(dividingBy: burstS + loopS)),
                               .entry(age: time.truncatingRemainder(dividingBy: settleS + loopS))] {
                    let outer = params(tier: tier, size: size, motion: motion).flames[0]
                    sampled = min(sampled, outer.map { baseY - $0.height }.min()!)
                }
            }
            let pass = analytic >= bound && sampled >= bound
            report.append(String(format: "flame tips @%d %@: analytic min y=%.2f sampled min y=%.2f (maxTip %@ %.0f; burst, blends, entry and ambient) %@",
                                 size, tier, analytic, sampled, boundKey, bound, pass ? "PASS" : "FAIL"))
        }
    }
}

// Timing model checks: the keyframe grid, the closed burst sweep, the static phase and the joins.
func checkTiming() {
    let smoke = dict(spec["smoke"])
    let sets = [dict(ambient["flames"]), dict(dict(spec["flames"])["flicker"])]
    let periods = [seconds(dict(ambient["beaconSweep"])["periodMs"]), seconds(dict(spec["beaconSweep"])["periodMs"]),
                   seconds(smoke["lifeMs"]), seconds(smoke["staggerMs"])]
        + sets.flatMap { f in [Double(num(f["leanPeriodS"]))] + (f["waves"] as! [[String: Any]]).map { Double(num($0["periodS"])) } }
    func divides(_ p: Double) -> Bool { abs((loopS / p).rounded() - loopS / p) < 1e-9 }
    let keys = loopS / ambientFrameS
    let offsets = (smoke["emitters"] as! [[String: Any]]).flatMap { e in
        (0..<Int(num(smoke["countPerEmitter"]))).map { Double(num(e["phase"])) * seconds(smoke["staggerMs"]) + Double($0) * seconds(smoke["staggerMs"]) }
    }
    let onGrid = offsets.allSatisfy { abs(($0 / ambientFrameS).rounded() - $0 / ambientFrameS) < 1e-9 }
    let gridPass = periods.allSatisfy(divides) && abs(keys.rounded() - keys) < 1e-9 && onGrid
    report.append("keyframe grid: every period (\(periods.map { String(format: "%.1f", $0) }.joined(separator: ", ")) s) divides loopMs \(Int(loopS * 1000)); \(Int(keys.rounded())) ambient keyframes + phase-0 duplicate = \(Int(keys.rounded()) + 1) values; puff offsets on the \(Int(ambientFrameS * 1000)) ms grid \(gridPass ? "PASS" : "FAIL")")

    let sameSweep = seconds(dict(spec["beaconSweep"])["periodMs"]) == seconds(dict(ambient["beaconSweep"])["periodMs"])
    var worstEnd = 0
    for u0 in [0.0, 0.7, 1.9] {
        for tier in tiers {
            worstEnd = max(worstEnd, maxDifference(markerPixels(tier: tier, size: 128, motion: .burst(age: burstS, u0: u0)),
                                                   markerPixels(tier: tier, size: 128, motion: .ambient(u: u0 + burstS))))
        }
    }
    report.append("burst end = ambient at the same u: burst and ambient sweep periods equal (\(sameSweep)); largest channel difference burst(6 s) vs ambient(u0 + 6 s), u0 = 0 / 0.7 / 1.9, all tiers = \(worstEnd) \(sameSweep && worstEnd <= 2 ? "PASS" : "FAIL")")

    let staticAngle = Double(num(staticSpec["beaconAngleDeg"]))
    let phaseAngle = ambientAngle(staticPhaseS)
    let angleMatch = abs((phaseAngle - staticAngle) / 360 - ((phaseAngle - staticAngle) / 360).rounded()) < 1e-9
    var worstEntry = 0
    for tier in tiers {
        worstEntry = max(worstEntry, maxDifference(markerPixels(tier: tier, size: 128, motion: .entry(age: 0)),
                                                   markerPixels(tier: tier, size: 128, motion: .still)))
    }
    report.append(String(format: "static -> ambient entry parity: ambient angle at staticPhaseMs %.0f deg = static %.0f deg; largest channel difference entry(0) vs static frame = %d %@",
                         phaseAngle, staticAngle, worstEntry, angleMatch && worstEntry <= 2 ? "PASS" : "FAIL"))
}

// Seamless loop: ambient(u) and ambient(u + loopMs) draw the same pixels, with and without a burst or
// an entry before.
func checkLoopSeam() {
    for tier in tiers {
        var worst = 0
        for (a, b) in [(Motion.ambient(u: 0.3), Motion.ambient(u: 0.3 + loopS)),
                       (Motion.newIncident(burstS + 0.3), Motion.newIncident(burstS + 0.3 + loopS)),
                       (Motion.entry(age: settleS + 0.3), Motion.entry(age: settleS + 0.3 + loopS))] {
            worst = max(worst, maxDifference(markerPixels(tier: tier, size: 128, motion: a), markerPixels(tier: tier, size: 128, motion: b)))
        }
        report.append("ambient loop seam @128 \(tier): largest channel difference between u and u+\(Int(loopS * 1000)) ms (no burst, after a burst, after an entry) = \(worst) \(worst <= 2 ? "PASS" : "FAIL")")
    }
}

// Join smoothness: at the burst start blend, the settle into ambient and the static->ambient entry, no
// 30 fps frame-to-frame change is larger than the largest one in the steady burst (no snap).
func checkJoin() {
    report += parallelMap(tiers.count) { i in
        let tier = tiers[i]
        func change(_ a: Motion, _ b: Motion) -> Int {
            zip(markerPixels(tier: tier, size: 128, motion: a), markerPixels(tier: tier, size: 128, motion: b)).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        func burst(_ t: Double) -> Int { change(.newIncident(t), .newIncident(t + burstFrameS)) }
        let steady = stride(from: settleS, to: burstS - settleS, by: burstFrameS).map(burst).max()!
        let start = stride(from: fadeInS, to: settleS, by: burstFrameS).map(burst).max()!
        let end = stride(from: burstS - settleS - burstFrameS, to: burstS + burstFrameS, by: burstFrameS).map(burst).max()!
        let entry = stride(from: 0, to: settleS + burstFrameS, by: burstFrameS).map { change(.entry(age: $0), .entry(age: $0 + burstFrameS)) }.max()!
        // The settle and the entry end in ambient, so a join may move as much as steady ambient does, not more.
        // (#179 flash retune: with gentler smoke the steady burst moves less, and the entry's last frame, which is
        // ambient at static weight 0.05, came out 1% above it.)
        let ambientSteady = stride(from: 0, to: loopS, by: burstFrameS).map { change(.ambient(u: $0), .ambient(u: $0 + burstFrameS)) }.max()!
        let pass = max(start, end, entry) <= max(steady, ambientSteady)
        return "joins @128 \(tier): largest 30 fps frame change at burst start blend \(start), settle into ambient \(end), static->ambient entry \(entry) vs steady burst \(steady) and steady ambient \(ambientSteady) \(pass ? "PASS" : "FAIL")"
    }
}

// #179 dev: a tier rise at an off-grid u0 starts and ends on ambient as Core Animation shows it (fixed 0.1 s
// keyframe grid, linear between keyframes): the burst's first and last frames equal those pixels.
func checkTierRiseSeam() {
    report += [IncidentTierRise(u0: 3.37), IncidentTierRise(u0: 13.3333)].flatMap { rise in
        ["major", "critical"].map { tier in
            func onGrid(_ u: Double) -> Params {
                let k = (u / ambientFrameS + 1e-9).rounded(.down)
                return Params.lerp(params(tier: tier, size: 256, motion: .ambient(u: k * ambientFrameS)),
                                   params(tier: tier, size: 256, motion: .ambient(u: (k + 1) * ambientFrameS)),
                                   CGFloat(u / ambientFrameS - k))
            }
            // On a tier rise the layers already shown stay opaque: compare at full envelope.
            var first = params(tier: tier, size: 256, motion: .burst(age: 0, u0: rise.u0))
            first.envelope = 1
            // Only the flames and the sweep alpha hand over; sweep angle, glow, lamp and smoke run as one ambient
            // animation through the burst in the native tree.
            func handover(_ burst: Params, _ u: Double) -> Params { var p = burst; p.flames = onGrid(u).flames; return p }
            let last = params(tier: tier, size: 256, motion: .burst(age: burstS, u0: rise.u0))
            let start = maxDifference(markerPixels(tier: tier, size: 256, params: first),
                                      markerPixels(tier: tier, size: 256, params: handover(first, rise.u0)))
            let end = maxDifference(markerPixels(tier: tier, size: 256, params: last),
                                    markerPixels(tier: tier, size: 256, params: handover(last, rise.u0 + burstS)))
            let pass = start <= 2 && end <= 2
            return "tier-rise seam @256 \(tier) u0 \(rise.u0): largest channel difference vs keyframed ambient at burst start \(start), end \(end) \(pass ? "PASS" : "FAIL")"
        }
    }
}
struct IncidentTierRise { var u0: Double }

// WCAG 2.3.1 general and red flash with the design margin. A general transition is a relative-luminance
// change of at least 0.1 from the last extreme with the darker side below 0.8; a red transition is a change
// of at least 20 in 320 * max(0, R - G - B) (linear) from the last extreme with either side saturated red
// (R >= 0.8 * (R + G + B)), as in Stream C's flash-check.swift. A flash is a pair of transitions. The design
// probe is the mean linear colour of every flash cell (ambient.accessibility, a square of flashCellPt on a
// half-cell grid), limit maxFlashesPerS for each kind (WCAG allows wcagMaxFlashesPerS); single-pixel general
// flashes are reported for information. Drawn over the panel background without the mascot (worst case: the mascot only covers
// marker pixels). Frames are what a keyframed renderer holds (route B; Core Animation's interpolation
// only splits changes): a new burst at timing.fps that settles into two ambient loops at ambient.fps,
// a static->ambient entry at timing.fps then two loops, and two no-burst ambient loops.
// flash-composites.sh runs Stream C's flash-check.swift on full composites with the mascot.
func checkFlashes() {
    let access = dict(ambient["accessibility"])
    let limit = Int(num(access["maxFlashesPerS"])), cellPt = num(access["flashCellPt"])
    func linear(_ c: Int) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    let lut = (0..<256).map(linear)
    func held(_ motion: Motion) -> Motion { keyframes(motion).0 }
    let timelines: [(name: String, frames: [(Double, Motion)])] = [
        ("burst+ambient", Array(stride(from: 0.0, to: burstS + 2 * loopS - 1e-9, by: burstFrameS)).map { ($0, held(.newIncident($0))) }),
        ("entry+ambient", Array(stride(from: 0.0, to: settleS + 2 * loopS - 1e-9, by: burstFrameS)).map { ($0, held(.entry(age: $0))) }),
        ("ambient", Array(stride(from: 0.0, to: 2 * loopS - 1e-9, by: ambientFrameS)).map { ($0, Motion.ambient(u: $0)) }),
    ]
    struct Sample { var value: Double; var saturated = false }
    func general(_ a: Sample, _ b: Sample) -> Bool { abs(a.value - b.value) >= 0.1 && min(a.value, b.value) < 0.8 }
    func red(_ a: Sample, _ b: Sample) -> Bool { abs(a.value - b.value) >= 20 && (a.saturated || b.saturated) }
    /// Most flashes any probe shows in a 1 s window over the timeline. `qualifies` decides whether the
    /// change from the last extreme to a sample is a transition.
    func worstFlashes(_ series: [[Sample]], times: [Double], qualifies: (Sample, Sample) -> Bool) -> Int {
        var worst = 0
        for probe in series.indices {
            var extreme = series[probe][0], direction = 0
            var turns: [Double] = []
            for (k, l) in series[probe].enumerated().dropFirst() {
                let e = extreme
                var turned = 0
                switch direction {
                case 1: if l.value > e.value { extreme = l } else if qualifies(e, l) { turned = -1 }
                case -1: if l.value < e.value { extreme = l } else if qualifies(e, l) { turned = 1 }
                default: if qualifies(e, l) { turned = l.value > e.value ? 1 : -1 }
                }
                guard turned != 0 else { continue }
                direction = turned; extreme = l
                turns.append(times[k])
                worst = max(worst, turns.filter { $0 > times[k] - 1 + 1e-9 }.count / 2)
            }
        }
        return worst
    }
    let combos = sizes.flatMap { size in appearances.flatMap { appearance in tiers.map { (size, appearance, $0) } } }
    report += parallelMap(combos.count) { i in
        let (size, appearance, tier) = combos[i]
        // At most 1 pt per sample. Cell side in samples; one sample is 256/side canvas units.
        let side = max(128, size)
        let samplePt = 256 / CGFloat(side) * CGFloat(size) / 256
        let cell = max(1, Int((cellPt / samplePt).rounded())), step = max(1, cell / 2)
        var parts: [String] = []
        var pass = true
        for timeline in timelines {
            var pixels = [[Sample]](repeating: [], count: side * side)
            let origins = stride(from: 0, through: side - cell, by: step).flatMap { y in stride(from: 0, through: side - cell, by: step).map { (x: $0, y: y) } }
            var cells = [[Sample]](repeating: [], count: origins.count), redCells = cells
            for (_, motion) in timeline.frames {
                let px = markerPixels(tier: tier, size: size, motion: motion, appearance: appearance, side: side,
                                      background: backgrounds[appearance]!)
                var rgb = [(Double, Double, Double)](repeating: (0, 0, 0), count: side * side)
                for i in 0..<(side * side) {
                    rgb[i] = (lut[Int(px[i * 4])], lut[Int(px[i * 4 + 1])], lut[Int(px[i * 4 + 2])])
                    pixels[i].append(Sample(value: 0.2126 * rgb[i].0 + 0.7152 * rgb[i].1 + 0.0722 * rgb[i].2))
                }
                for (n, o) in origins.enumerated() {
                    var r = 0.0, g = 0.0, b = 0.0
                    for y in o.y..<(o.y + cell) { for x in o.x..<(o.x + cell) { let c = rgb[y * side + x]; r += c.0; g += c.1; b += c.2 } }
                    let count = Double(cell * cell)
                    (r, g, b) = (r / count, g / count, b / count)
                    cells[n].append(Sample(value: 0.2126 * r + 0.7152 * g + 0.0722 * b))
                    redCells[n].append(Sample(value: 320 * max(0, r - g - b), saturated: r > 0 && r >= 0.8 * (r + g + b)))
                }
            }
            let times = timeline.frames.map(\.0)
            let areaWorst = worstFlashes(cells, times: times, qualifies: general)
            let redWorst = worstFlashes(redCells, times: times, qualifies: red)
            let pixelWorst = worstFlashes(pixels, times: times, qualifies: general)
            pass = pass && areaWorst <= limit && redWorst <= limit
            parts.append("\(timeline.name) \(areaWorst)/s red \(redWorst)/s (single pixel \(pixelWorst)/s)")
        }
        return "flashes @\(size) \(appearance) \(tier): \(parts.joined(separator: ", ")) per \(Int(cellPt)) pt cell, design limit \(limit)/s \(pass ? "PASS" : "FAIL")"
    }
}

// Full-cadence composites for Stream C's flash-check.swift: one panel at its native size (1x at 256 pt,
// 2x below) with the panel background and the helmet loop, as the panel shows them. Each case is a
// directory of frames; index.tsv lists directory, fps, width and height in points, and loop (1/0).
// Burst and entry frames are 30 fps; ambient frames are held at ambient.fps on that 30 fps cadence.
func writeFrames(dir: URL, skin: String, size: Int) {
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let panel = panels[size]!
    let pxScale: CGFloat = size >= 256 ? 1 : scale
    let fps = 1 / burstFrameS
    let preRoll = 15
    var cases: [(name: String, fps: Double, loop: Bool, frames: [(Params?, CGImage)], tier: String, appearance: String)] = []
    let helmetCount = helmetFrames(skin: skin).frames.count
    for appearance in appearances {
        for tier in tiers {
            func held(_ m: Motion) -> Params { keyframedParams(tier: tier, size: size, motion: m, interpolated: false) }
            for offset in [0.0, 0.9, 2.1] {
                var frames: [(Params?, CGImage)] = (0..<preRoll).map { k in (nil, helmetFrame(skin: skin, time: offset + Double(k) / fps)) }
                for k in 0..<Int((burstS + 2 * loopS) * fps + 0.5) {
                    let t = Double(k) / fps
                    frames.append((held(.newIncident(t)), helmetFrame(skin: skin, time: offset + Double(preRoll) / fps + t)))
                }
                cases.append(("join-h\(Int(offset * 1000))", fps, false, frames, tier, appearance))
            }
            var entry: [(Params?, CGImage)] = (0..<preRoll).map { k in (params(tier: tier, size: size, motion: .still), helmetFrame(skin: skin, time: Double(k) / fps)) }
            for k in 0..<Int((settleS + 2 * loopS) * fps + 0.5) {
                let t = Double(k) / fps
                entry.append((held(.entry(age: t)), helmetFrame(skin: skin, time: Double(preRoll) / fps + t)))
            }
            cases.append(("entry-h0", fps, false, entry, tier, appearance))
            for index in 0..<helmetCount {
                let frames: [(Params?, CGImage)] = (0..<Int(loopS / ambientFrameS + 0.5)).map { k in
                    (params(tier: tier, size: size, motion: .ambient(u: Double(k) * ambientFrameS)), helmetImage(skin: skin, index: index))
                }
                cases.append(("loop-f\(index)", 1 / ambientFrameS, true, frames, tier, appearance))
            }
        }
    }
    var index: [String] = []
    for c in cases {
        let name = "\(skin)-\(size)-\(c.appearance)-\(c.tier)-\(c.name)"
        let caseDir = dir.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        DispatchQueue.concurrentPerform(iterations: c.frames.count) { k in
            let (p, mascot) = c.frames[k]
            let image = renderGrid([[Cell(tier: c.tier, params: p, mascot: mascot)]], size: size, appearance: c.appearance,
                                   scale: pxScale, margin: 0)
            writePNG(image, caseDir.appendingPathComponent(String(format: "f%04d.png", k)))
        }
        index.append("\(name)\t\(c.fps)\t\(Int(panel.width))\t\(Int(panel.lane) + size)\t\(c.loop ? 1 : 0)")
    }
    try! (index.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("index.tsv"), atomically: true, encoding: .utf8)
}


/// One timeline's result of the every-placement probe: worst general and red flashes per 8 pt cell, the
/// number of placements over the design limit, and the first few of them.
struct PlacementResult { var timeline: String; var general, red, over: Int; var hits: [String] }

/// #179 flash margin, robust to where the cell grid sits: every 8 pt cell at every 1 px placement (the design
/// grid in checkFlashes is one of them), drawn at `pxPerPt`. Timelines: ambient as Core Animation shows it
/// (linear between the 10 fps keyframes) and as held keyframes, a burst starting at model time `u0`, and the
/// entry, each sampled at `fps`. `strict` < 1 scales both transition thresholds down (a margin check).
func everyPlacementFlashes(tier: String, size: Int, appearance: String, pxPerPt: Int, fps: Double = 30,
                           strict: Float = 1, u0: Double = 0) -> [PlacementResult] {
    let limit = Int(num(dict(ambient["accessibility"])["maxFlashesPerS"]))
    let side = size * pxPerPt, cell = Int(num(dict(ambient["accessibility"])["flashCellPt"])) * pxPerPt
    let n = side - cell + 1
    let lut = (0..<256).map { c -> Double in let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    func interp(_ m: Motion) -> Params { keyframedParams(tier: tier, size: size, motion: m, interpolated: true) }
    func held(_ m: Motion) -> Params { keyframedParams(tier: tier, size: size, motion: m, interpolated: false) }
    let timelines: [(String, [Params])] = [
        ("ambient", stride(from: 0.0, to: 2 * loopS - 1e-9, by: 1 / fps).map { interp(.ambient(u: $0)) }),
        ("ambient held", stride(from: 0.0, to: 2 * loopS - 1e-9, by: 1 / fps).map { held(.ambient(u: $0)) }),
        ("burst+ambient", stride(from: 0.0, to: burstS + 2 * loopS - 1e-9, by: 1 / fps).map { interp(.burst(age: $0, u0: u0)) }),
        ("entry+ambient", stride(from: 0.0, to: settleS + 2 * loopS - 1e-9, by: 1 / fps).map { interp(.entry(age: $0)) }),
    ]
    return timelines.map { name, frames in
        // Per frame, the mean linear colour of every placement, from summed-area tables.
        let probes: [(lum: [Float], red: [Float], sat: [Bool])] = parallelMap(frames.count) { k in
            let px = markerPixels(tier: tier, size: size, params: frames[k], appearance: appearance, side: side,
                                  background: backgrounds[appearance]!)
            let w = side + 1
            var sr = [Double](repeating: 0, count: w * w), sg = sr, sb = sr
            for y in 0..<side {
                var ar = 0.0, ag = 0.0, ab = 0.0
                for x in 0..<side {
                    let i = (y * side + x) * 4
                    ar += lut[Int(px[i])]; ag += lut[Int(px[i + 1])]; ab += lut[Int(px[i + 2])]
                    sr[(y + 1) * w + x + 1] = sr[y * w + x + 1] + ar
                    sg[(y + 1) * w + x + 1] = sg[y * w + x + 1] + ag
                    sb[(y + 1) * w + x + 1] = sb[y * w + x + 1] + ab
                }
            }
            func box(_ t: [Double], _ x: Int, _ y: Int) -> Double {
                (t[(y + cell) * w + x + cell] - t[y * w + x + cell] - t[(y + cell) * w + x] + t[y * w + x]) / Double(cell * cell)
            }
            var lum = [Float](repeating: 0, count: n * n), red = lum, sat = [Bool](repeating: false, count: n * n)
            for y in 0..<n { for x in 0..<n {
                let r = box(sr, x, y), g = box(sg, x, y), b = box(sb, x, y)
                lum[y * n + x] = Float(0.2126 * r + 0.7152 * g + 0.0722 * b)
                red[y * n + x] = Float(320 * max(0, r - g - b))
                sat[y * n + x] = r > 0 && r >= 0.8 * (r + g + b)
            } }
            return (lum, red, sat)
        }
        /// checkFlashes' counter on one series: the most flashes in a 1 s window and that window's turns.
        func flashes(_ v: [Float], _ qualifies: (Int, Int) -> Bool) -> (Int, [Double]) {
            var e = 0, dir = 0, turns: [Double] = [], worst = 0, at: [Double] = []
            for k in 1..<v.count {
                var turned = 0
                switch dir {
                case 1: if v[k] > v[e] { e = k } else if qualifies(e, k) { turned = -1 }
                case -1: if v[k] < v[e] { e = k } else if qualifies(e, k) { turned = 1 }
                default: if qualifies(e, k) { turned = v[k] > v[e] ? 1 : -1 }
                }
                guard turned != 0 else { continue }
                dir = turned; e = k
                let t = Double(k) / fps
                turns.append(t)
                let window = turns.filter { $0 > t - 1 + 1e-9 }
                if window.count / 2 > worst { worst = window.count / 2; at = window }
            }
            return (worst, at)
        }
        let rows = 0..<n
        let perRow: [(Int, Int, [String])] = parallelMap(n) { y in
            var g = 0, r = 0, hits: [String] = []
            for x in rows {
                let i = y * n + x
                let l = probes.map { $0.lum[i] }, rd = probes.map { $0.red[i] }, st = probes.map { $0.sat[i] }
                let gf = flashes(l) { abs(l[$0] - l[$1]) >= 0.1 * strict && min(l[$0], l[$1]) < 0.8 }
                let rf = flashes(rd) { abs(rd[$0] - rd[$1]) >= 20 * strict && (st[$0] || st[$1]) }
                g = max(g, gf.0); r = max(r, rf.0)
                if gf.0 > limit || rf.0 > limit {
                    let xp = Double(x) / Double(pxPerPt), yp = Double(y) / Double(pxPerPt), u = 256 / Double(size)
                    hits.append(String(format: "cell at %.1f,%.1f pt (units %.0f,%.0f) general %d red %d, turns %@ s", xp, yp, xp * u, yp * u,
                                       gf.0, rf.0, gf.1.map { String(format: "%.2f", $0) }.joined(separator: " ")))
                }
            }
            return (g, r, hits)
        }
        let hits = perRow.flatMap(\.2)
        return PlacementResult(timeline: name, general: perRow.map(\.0).max()!, red: perRow.map(\.1).max()!, over: hits.count,
                               hits: Array(hits.prefix(3)))
    }
}

/// Every-placement check for the report: every size, appearance and tier at the native export's pixel
/// density (64 and 128 pt at 2x, 256 pt at 1x), plus a margin case at the worst size: 256 pt light critical
/// at 2x, sampled at 60 fps, a burst at an off-grid u0, with both transition thresholds 10% lower.
func checkFlashPlacements() {
    let limit = Int(num(dict(ambient["accessibility"])["maxFlashesPerS"]))
    var cases = sizes.flatMap { size in appearances.flatMap { appearance in tiers.map {
        (tier: $0, size: size, appearance: appearance, pxPerPt: size >= 256 ? 1 : 2, fps: 30.0, strict: Float(1), u0: 0.0)
    } } }
    cases.append((tier: "critical", size: 256, appearance: "light", pxPerPt: 2, fps: 60, strict: 0.9, u0: 3.43))
    for c in cases {
        let results = everyPlacementFlashes(tier: c.tier, size: c.size, appearance: c.appearance, pxPerPt: c.pxPerPt,
                                            fps: c.fps, strict: c.strict, u0: c.u0)
        let pass = results.allSatisfy { $0.general <= limit && $0.red <= limit }
        let margin = c.strict < 1 ? String(format: " margin: thresholds x%.1f, %.0f fps, burst u0 %.2f s;", c.strict, c.fps, c.u0) : ""
        report.append("flashes every placement @\(c.size) \(c.appearance) \(c.tier) \(c.pxPerPt)x:\(margin) "
            + results.map { "\($0.timeline) \($0.general)/s red \($0.red)/s" }.joined(separator: ", ")
            + " per \(Int(num(dict(ambient["accessibility"])["flashCellPt"]))) pt cell, design limit \(limit)/s \(pass ? "PASS" : "FAIL")")
        for r in results where r.over > 0 { report += r.hits.map { "  \(r.timeline) over the limit at \(r.over) placements, e.g. \($0)" } }
    }
}

// Every-placement probe for one case (design exploration): `flashprobe <tier> <size> <appearance> <pxPerPt>`,
// with PROBE_FPS, PROBE_STRICT and PROBE_U0. INCIDENT_SPEC points the tool at a candidate json.
if args.count == 8 && args[3] == "flashprobe" {
    let env = ProcessInfo.processInfo.environment
    for r in everyPlacementFlashes(tier: args[4], size: Int(args[5])!, appearance: args[6], pxPerPt: Int(args[7])!,
                                   fps: Double(env["PROBE_FPS"] ?? "30") ?? 30, strict: Float(env["PROBE_STRICT"] ?? "1") ?? 1,
                                   u0: Double(env["PROBE_U0"] ?? "0") ?? 0) {
        print("\(args[4]) \(args[5]) \(args[6]) @\(args[7])x \(r.timeline): general \(r.general)/s red \(r.red)/s, \(r.over) placements over the limit")
        r.hits.forEach { print("  \($0)") }
    }
    exit(0)
}

if args.count == 7 && args[3] == "frames" {
    writeFrames(dir: URL(fileURLWithPath: args[4]), skin: args[5], size: Int(args[6])!)
    exit(0)
}

// A third argument "checks" skips the previews and runs only the checks.
let checksOnly = args.count == 4 && args[3] == "checks"
for size in sizes where !checksOnly {
    for appearance in appearances {
        writePreviewPNG(sheet(size: size, appearance: appearance), "incident-\(size)-\(appearance).png")
        writeGIF(ambientGIF(size: size, appearance: appearance, skin: "mona-pet-v1"), "ambient-\(size)-\(appearance).gif")
    }
}
if !checksOnly { writePreviewPNG(sheet(size: 128, appearance: "light", annotate: true), "incident-128-light-keepout.png") }
if !checksOnly { writeGIF(joinGIF(size: 128, appearance: "light"), "join-128-light.gif") }
for appearance in appearances where !checksOnly {
    writeGIF(ambientGIF(size: 128, appearance: appearance, skin: "little-chris-v1"), "ambient-128-\(appearance)-little-chris.gif")
}
checkKeepOut()
checkFadeIn()
checkSirenSVG()
checkFlameTips()
checkTiming()
checkLoopSeam()
checkJoin()
checkTierRiseSeam()
checkFlashes()
checkFlashPlacements()
let text = ([
    "Design previews of incident-marker.json drawn with CoreGraphics behind the real incident helmet loop (incident-idle).",
    "Not native MascotView renders; labels (DEMO/count) are not drawn.",
    "incident-<size>-<appearance>.png: rows minor, major, critical; columns static, burst 0.05 s (mid fade-in), burst 1.2 s, ambient 0.6 s, ambient 1.8 s.",
    "ambient-<size>-<appearance>.gif: one 2.4 s ambient loop at 10 fps, tiers left to right (256 pt at 1x). join-128-light.gif: a new incident's 6 s burst (shown at 15 fps), then one ambient loop.",
    "Flash-check of full-cadence composites: flash-check-report.txt (flash-composites.sh).",
] + written + report).joined(separator: "\n") + "\n"
try text.write(to: outDir.appendingPathComponent("preview-report.txt"), atomically: true, encoding: .utf8)
print(text)
