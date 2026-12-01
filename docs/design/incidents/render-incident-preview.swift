// Design preview renderer for the #37 incident marker and its #179 ambient motion.
// Draws incident-marker.json with CoreGraphics behind real mascot frames.
// These are design previews, not native MascotView renders.
//
// Usage: swift docs/design/incidents/render-incident-preview.swift <repo-root> <out-dir> [checks]

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard (3...4).contains(args.count) else { fatalError("usage: render-incident-preview.swift <repo-root> <out-dir> [checks]") }
let root = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let spec = try JSONSerialization.jsonObject(
    with: Data(contentsOf: root.appendingPathComponent("docs/design/incidents/incident-marker.json"))) as! [String: Any]

func dict(_ o: Any?) -> [String: Any] { o as! [String: Any] }
func num(_ o: Any?) -> CGFloat { CGFloat((o as! NSNumber).doubleValue) }
func nums(_ o: Any?) -> [CGFloat] { (o as! [NSNumber]).map { CGFloat($0.doubleValue) } }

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

let ambient = dict(spec["ambient"])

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

/// What to draw at an instant. `still` is the static frame. Otherwise `time` drives flames and smoke,
/// `ambientWeight` lerps burst parameters (0) to ambient ones (1), `angle` is the sweep angle and
/// `envelope` the new-incident fade-in opacity.
struct Motion {
    var still = false
    var time: Double = 0
    var ambientWeight: CGFloat = 1
    var angle: CGFloat = -90
    var envelope: CGFloat = 1

    static let staticFrame = Motion(still: true)

    /// A new incident's burst, `time` s after it started; past burstMs it is the ambient loop that follows.
    static func burst(_ time: Double) -> Motion {
        let timing = dict(spec["timing"])
        let duration = Double(num(timing["burstMs"])) / 1000, settle = Double(num(timing["settleMs"])) / 1000
        let fadeIn = Double(num(timing["fadeInMs"])) / 1000
        let burstSpeed = 360 / (Double(num(dict(spec["beaconSweep"])["periodMs"])) / 1000)
        let ambientSpeed = 360 / (Double(num(dict(ambient["beaconSweep"])["periodMs"])) / 1000)
        // The sweep angle is the integral of its speed, eased linearly from burst to ambient over the settle.
        let steady = min(time, duration - settle)
        var angle = -90 + burstSpeed * steady
        let ramp = min(max(time - (duration - settle), 0), settle)
        angle += burstSpeed * ramp - (burstSpeed - ambientSpeed) * ramp * ramp / (2 * settle)
        angle += ambientSpeed * max(time - duration, 0)
        let weight = min(max((time - (duration - settle)) / settle, 0), 1)
        let envelope = time < fadeIn ? cubicBezierEase(CGFloat(time / fadeIn), nums(timing["fadeInCurve"])) : 1
        return Motion(time: time, ambientWeight: CGFloat(weight),
                      angle: CGFloat(angle.truncatingRemainder(dividingBy: 360)), envelope: envelope)
    }

    /// The ambient loop with no burst before it (baseline, resume, reveal).
    static func ambientLoop(_ time: Double) -> Motion {
        let sweep = dict(ambient["beaconSweep"])
        let angle = num(sweep["startAngleDeg"]) + CGFloat(time * 1000 / Double(num(sweep["periodMs"]))) * 360
        return Motion(time: time, ambientWeight: 1, angle: angle.truncatingRemainder(dividingBy: 360))
    }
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

// Draws the marker for one tier into ctx, already transformed to canvas units.
func drawMarker(_ ctx: CGContext, tier: String, appearance: String, size: Int, motion: Motion, unitsPerPt: CGFloat) {
    let tierSpec = dict(dict(spec["tiers"])[tier])
    let staticSpec = dict(spec["static"])
    let envelope = motion.envelope
    let w = motion.ambientWeight
    let time: Double? = motion.still ? nil : motion.time

    // Beacon sweep.
    let sweep = dict(spec["beaconSweep"])
    let center = nums(sweep["center"])
    let angle: CGFloat = motion.still ? num(staticSpec["beaconAngleDeg"]) : motion.angle
    let sweepAlpha = (motion.still ? num(staticSpec["beaconAlpha"])
                      : lerp(num(sweep["alpha"]), num(dict(ambient["beaconSweep"])["alpha"]), w)) * envelope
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
    if tierSpec["smoke"] as? Bool == true {
        let smoke = dict(spec["smoke"])
        let lobes = smoke["puffCluster"] as! [[String: Any]]
        let softStart = num(smoke["softEdgeStart"])
        func puff(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ alpha: CGFloat) {
            for lobe in lobes {
                let lr = r * num(lobe["rScale"])
                let c = CGPoint(x: cx + num(lobe["dx"]) * r, y: cy + num(lobe["dy"]) * r)
                let col = color(appearance, "incident.smoke", alpha: alpha)
                let g = CGGradient(colorsSpace: nil, colors: [col, col, col.copy(alpha: 0)!] as CFArray,
                                   locations: [0, softStart, 1])!
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: lr, options: [])
            }
        }
        let override = dict(spec["sizeOverrides"])["\(size)"] as? [String: Any]
        let minR = num(override?["smokeMinRadius"] ?? 0)
        if let time {
            let life = num(smoke["lifeMs"]) / 1000
            let count = Int(num(override?["smokeCountPerEmitter"] ?? smoke["countPerEmitter"]))
            let stagger = num(smoke["staggerMs"]) / 1000
            let radii = nums(smoke["radius"]), alphas = nums(smoke["alphaScale"])
            let curve = nums(dict(smoke["curve"])["motion"])
            let alphaIn = num(dict(ambient["smoke"])["alphaInFraction"])
            for e in smoke["emitters"] as! [[String: Any]] {
                for k in 0..<count {
                    let age = (CGFloat(time) + num(e["phase"]) * stagger + CGFloat(k) * stagger)
                        .truncatingRemainder(dividingBy: life) / life
                    let p = cubicBezierEase(age, curve)
                    let r = max(minR, radii[0] + (radii[1] - radii[0]) * p)
                    let ramp = alphaIn > 0 ? min(1, age / alphaIn) : 1
                    let a = (alphas[0] + (alphas[1] - alphas[0]) * age) * ramp * envelope
                    let cx = num(e["x"]) + num(e["dx"]) * p, cy = num(e["y"]) + num(e["dy"]) * p
                    puff(cx, cy, r, a)
                }
            }
        } else {
            for still in smoke["static"] as! [[String: Any]] {
                let r = max(minR, num(still["r"]))
                puff(num(still["cx"]), num(still["cy"]), r, num(staticSpec["smokeAlphaScale"]))
            }
        }
    }

    // Flames: the fade-in envelope is opacity of the whole flame layer; heights are not scaled.
    if let tierFlames = tierSpec["flames"] as? String {
        ctx.saveGState()
        ctx.setAlpha(envelope)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let flames = dict(spec["flames"])
        let baseY = num(flames["baseY"])
        let shape = dict(flames["shape"])
        let c1 = nums(shape["leftControl1"]), c2 = nums(shape["leftControl2"]), tipLean = num(shape["tipLeanFactor"])
        let override = dict(spec["sizeOverrides"])["\(size)"] as? [String: Any]
        let allowed = override?["nestedScaleTokens"] as? [String]
        let layers = (flames["nestedScales"] as! [[String: Any]]).filter { allowed?.contains($0["token"] as! String) ?? true }
        let tier = String(tierFlames.dropFirst("flames.".count))
        let burstSet = dict(flames["flicker"]), ambientSet = dict(ambient["flames"])
        let lags = dict(ambientSet["nestedPhaseLag"])
        let ambientLean = (dict(ambient["sizeOverrides"])["\(size)"] as? [String: Any])?["leanUnits"].map { num($0) }
        for (index, layer) in layers.enumerated() {
            let path = CGMutablePath()
            for t in tongues(tier, size: size) {
                var (h, lean): (CGFloat, CGFloat)
                if let time {
                    let b = flicker(t, time: time, set: burstSet)
                    let a = flicker(t, time: time, set: ambientSet, lag: num(lags[layer["token"] as! String]), leanUnits: ambientLean)
                    (h, lean) = (lerp(b.height, a.height, w), lerp(b.lean, a.lean, w))
                } else {
                    (h, lean) = (t.height * num(staticSpec["flameHeightFactor"]), num(staticSpec["flameLean"]))
                }
                h *= num(layer["height"])
                let w = t.halfWidth * num(layer["width"])
                lean *= num(layer["height"])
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
    let glow = dict(siren["glow"])
    let gc = nums(glow["center"])
    // #179: the glow and the dome lamp pulse once per sweep turn (burst and ambient); the static frame keeps siren.glow.
    let pulseSpec = dict(ambient["siren"])
    let pulse: CGFloat? = motion.still ? nil : 0.5 + 0.5 * cos((angle - num(pulseSpec["peakAngleDeg"])) * .pi / 180)
    let glowAlpha = pulse.map { lerp(nums(pulseSpec["glowAlpha"])[0], nums(pulseSpec["glowAlpha"])[1], $0) } ?? num(glow["alpha"])
    let glowRadius = pulse.map { lerp(nums(pulseSpec["glowRadius"])[0], nums(pulseSpec["glowRadius"])[1], $0) } ?? num(glow["radius"])
    let glowColor = color(appearance, "incident.beacon", alpha: glowAlpha)
    let glowGradient = CGGradient(colorsSpace: nil, colors: [glowColor, glowColor.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glowGradient, startCenter: CGPoint(x: gc[0], y: gc[1]), startRadius: 0,
                           endCenter: CGPoint(x: gc[0], y: gc[1]), endRadius: glowRadius, options: [])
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
    if let pulse {
        let lamp = dict(pulseSpec["lamp"]), lc = nums(lamp["center"]), alphas = nums(lamp["alpha"])
        let tint = color(appearance, lamp["token"] as! String, alpha: lerp(alphas[0], alphas[1], pulse))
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
let ambientFrameS = 1 / Double(num(ambient["fps"]))
let loopS = Double(num(ambient["loopMs"])) / 1000
let burstS = Double(num(dict(spec["timing"])["burstMs"])) / 1000
let burstFrameS = 1 / Double(num(dict(spec["timing"])["fps"]))

/// During an incident the helmet loop (#138 incident-idle) stands in for every mood, so every preview
/// draws it at the same instant as the marker.
var imageCache: [String: CGImage] = [:]
func helmetFrame(skin: String, time: Double) -> CGImage {
    let manifest = try! JSONSerialization.jsonObject(
        with: Data(contentsOf: root.appendingPathComponent("assets/mascots/\(skin)/manifest.json"))) as! [String: Any]
    let loop = dict(dict(manifest["states"])["incident-idle"])
    let durations = nums(loop["durationMs"]).map { Double($0) / 1000 }, frames = loop["frames"] as! [String]
    var t = time.truncatingRemainder(dividingBy: durations.reduce(0, +)), index = 0
    while t >= durations[index] { t -= durations[index]; index += 1 }
    let path = "assets/mascots/\(skin)/\(frames[index])"
    if let cached = imageCache[path] { return cached }
    let image = loadImage(path)
    imageCache[path] = image
    return image
}

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

struct Cell { var tier: String; var motion: Motion; var mascotTime: Double }

/// A grid of panels (rows x columns), each the marker under the helmet frame, at `scale` pixels per point.
func renderGrid(_ grid: [[Cell]], size: Int, appearance: String, skin: String, annotate: Bool = false,
                scale: CGFloat = scale) -> CGImage {
    let s = CGFloat(size)
    let panel = panels[size]!
    let cellW = panel.width + 16, cellH = panel.lane + s + 16
    let width = Int(cellW * CGFloat(grid[0].count) * scale), height = Int(cellH * CGFloat(grid.count) * scale)
    let ctx = makeContext(width, height)
    ctx.setFillColor(backgrounds[appearance]!)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Flip to y-down points.
    ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: scale, y: -scale)
    let unitsPerPt = 256 / s
    for (row, cells) in grid.enumerated() {
        for (col, cell) in cells.enumerated() {
            let originX = CGFloat(col) * cellW + 8 + (panel.width - s) / 2
            let originY = CGFloat(row) * cellH + 8 + panel.lane
            ctx.saveGState()
            ctx.clip(to: CGRect(x: CGFloat(col) * cellW + 8, y: CGFloat(row) * cellH + 8, width: panel.width, height: panel.lane + s))
            ctx.translateBy(x: originX, y: originY)
            ctx.scaleBy(x: s / 256, y: s / 256)
            ctx.saveGState()
            ctx.clip(to: CGRect(x: -(panel.width - s) / 2 * unitsPerPt, y: num(dict(spec["keepOut"])["topBandMaxY"]),
                                width: panel.width * unitsPerPt, height: 256))
            drawMarker(ctx, tier: cell.tier, appearance: appearance, size: size, motion: cell.motion, unitsPerPt: unitsPerPt)
            ctx.restoreGState()
            // Mascot art on top. CGContext draws images y-up, so flip locally.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: 256); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(helmetFrame(skin: skin, time: cell.mascotTime), in: CGRect(x: 0, y: 0, width: 256, height: 256))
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

func writePNG(_ image: CGImage, _ name: String) {
    let dest = CGImageDestinationCreateWithURL(outDir.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(name)") }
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

// Contact sheets: rows minor/major/critical; columns static, a new incident's burst at 0.05 s (mid fade-in)
// and 1.2 s, then the ambient loop at 0.6 s and 1.8 s.
let sheetColumns: [(label: String, motion: Motion, mascotTime: Double)] = [
    ("static", .staticFrame, 0), ("burst 0.05 s", .burst(0.05), 0.05), ("burst 1.2 s", .burst(1.2), 1.2),
    ("ambient 0.6 s", .ambientLoop(0.6), 0.6), ("ambient 1.8 s", .ambientLoop(1.8), 1.8),
]
func sheet(size: Int, appearance: String, skin: String = "mona-pet-v1", annotate: Bool = false) -> CGImage {
    renderGrid(tiers.map { tier in sheetColumns.map { Cell(tier: tier, motion: $0.motion, mascotTime: $0.mascotTime) } },
               size: size, appearance: appearance, skin: skin, annotate: annotate)
}

/// The ambient loop with no burst: one loop at ambient.fps, tiers side by side. 256 pt GIFs are 1x to keep
/// the repository light.
func ambientGIF(size: Int, appearance: String, skin: String) -> [(image: CGImage, delay: Double)] {
    stride(from: 0.0, to: loopS - 1e-9, by: ambientFrameS).map { t in
        (renderGrid([tiers.map { Cell(tier: $0, motion: .ambientLoop(t), mascotTime: t) }], size: size, appearance: appearance, skin: skin,
                    scale: size >= 256 ? 1 : scale), ambientFrameS)
    }
}

/// A new incident: the burst (sampled at half timing.fps to keep the file small; the checks use every
/// frame), then one ambient loop at ambient.fps.
func joinGIF(size: Int, appearance: String) -> [(image: CGImage, delay: Double)] {
    let times = Array(stride(from: 0.0, to: burstS - 1e-9, by: 2 * burstFrameS)).map { ($0, 2 * burstFrameS) }
        + Array(stride(from: burstS, to: burstS + loopS - 1e-9, by: ambientFrameS)).map { ($0, ambientFrameS) }
    return times.map { t, delay in
        (renderGrid([tiers.map { Cell(tier: $0, motion: .burst(t), mascotTime: t) }], size: size, appearance: appearance,
                    skin: "mona-pet-v1"), delay)
    }
}

var report: [String] = []

/// Draws one marker alone at 256 units over `background` (nil: transparent) and returns its RGBA bytes.
func markerPixels(tier: String, size: Int, motion: Motion, appearance: String = "light", side: Int = 256,
                  background: CGColor? = nil) -> [UInt8] {
    let ctx = makeContext(side, side)
    if let background { ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    ctx.translateBy(x: 0, y: CGFloat(side)); ctx.scaleBy(x: CGFloat(side) / 256, y: -CGFloat(side) / 256)
    drawMarker(ctx, tier: tier, appearance: appearance, size: size, motion: motion, unitsPerPt: 256 / CGFloat(size))
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: side * side * 4))
}

/// Every instant the checks sample: the static frame, a new incident's burst and settle at timing.fps
/// (plus one ambient loop after it), and the no-burst ambient loop at 60 samples a second.
let checkedMotions: [Motion] = [.staticFrame]
    + stride(from: 0.0, to: burstS + loopS, by: burstFrameS).map { Motion.burst($0) }
    + stride(from: 0.0, to: loopS, by: 1.0 / 60).map { Motion.ambientLoop($0) }

// Keep-out check: draw each marker alone, unclipped, and look for alpha above the band.
func checkKeepOut() {
    let band = Int(num(dict(spec["keepOut"])["topBandMaxY"]))
    for size in sizes {
        for tier in tiers {
            var worstTop = 256
            for motion in checkedMotions {
                let data = markerPixels(tier: tier, size: size, motion: motion)
                rows: for y in 0..<256 {
                    for x in 0..<256 where data[(y * 256 + x) * 4 + 3] > 0 {
                        worstTop = min(worstTop, y); break rows
                    }
                }
            }
            report.append("keep-out @\(size) \(tier): topmost marker row y=\(worstTop) (band y<\(band)) \(worstTop >= band ? "PASS" : "FAIL") over \(checkedMotions.count) frames (static, burst + settle + 1 ambient loop at 30 fps, ambient loop at 60 fps)")
        }
    }
}

// Fade-in check: a new-incident burst starts fully transparent and reaches full opacity at fadeInMs.
// Coverage is compared with the same instant drawn at full opacity, since the siren pulse also moves.
func checkFadeIn() {
    let fadeIn = Double(num(dict(spec["timing"])["fadeInMs"])) / 1000
    func coverage(_ tier: String, _ motion: Motion) -> Int {
        markerPixels(tier: tier, size: 128, motion: motion).enumerated().reduce(0) { $0 + ($1.offset % 4 == 3 ? Int($1.element) : 0) }
    }
    for tier in tiers {
        let ratios = [0.0, fadeIn / 2, fadeIn].map { time -> Double in
            var full = Motion.burst(time)
            full.envelope = 1
            return Double(coverage(tier, .burst(time))) / Double(coverage(tier, full))
        }
        let pass = ratios[0] == 0 && ratios[1] > 0 && ratios[1] < 1 && ratios[2] == 1
        report.append("fade-in @128 \(tier): coverage vs full opacity at 0 / \(Int(fadeIn * 500)) / \(Int(fadeIn * 1000)) ms = \(ratios.map { String(format: "%.3f", $0) }.joined(separator: " / ")) \(pass ? "PASS" : "FAIL")")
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
// the ambient flicker and the settle between them. Uses the analytic maximum of each formula and a
// 1 ms sample of 60 s of the ambient loop and of a burst with its settle.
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
            let list = tongues(tier, size: size)
            let analytic = list.map { baseY - $0.height * peakFactor }.min()!
            var sampled = CGFloat.greatestFiniteMagnitude
            for ms in stride(from: 0, through: 60_000, by: 1) {
                let time = Double(ms) / 1000
                let joined = Motion.burst(time.truncatingRemainder(dividingBy: burstS + loopS))
                for t in list {
                    let a = flicker(t, time: time, set: sets[1]).height
                    let b = flicker(t, time: joined.time, set: sets[0]).height
                    let c = flicker(t, time: joined.time, set: sets[1]).height
                    sampled = min(sampled, baseY - max(a, lerp(b, c, joined.ambientWeight)))
                }
            }
            let pass = analytic >= bound && sampled >= bound
            report.append(String(format: "flame tips @%d %@: analytic min y=%.2f sampled min y=%.2f (maxTip %@ %.0f; burst, settle and ambient) %@",
                                 size, tier, analytic, sampled, boundKey, bound, pass ? "PASS" : "FAIL"))
        }
    }
}

// Seamless loop: ambient(t) and ambient(t + loopMs) draw the same pixels, with and without a burst before.
func checkLoopSeam() {
    for tier in tiers {
        var worst = 0
        for (a, b) in [(Motion.ambientLoop(0.3), Motion.ambientLoop(0.3 + loopS)),
                       (Motion.burst(burstS + 0.3), Motion.burst(burstS + 0.3 + loopS))] {
            let pa = markerPixels(tier: tier, size: 128, motion: a), pb = markerPixels(tier: tier, size: 128, motion: b)
            worst = max(worst, zip(pa, pb).map { abs(Int($0) - Int($1)) }.max()!)
        }
        report.append("ambient loop seam @128 \(tier): largest channel difference between t and t+\(Int(loopS * 1000)) ms = \(worst) \(worst <= 2 ? "PASS" : "FAIL")")
    }
}

// Join smoothness: during the settle into ambient, no 30 fps frame-to-frame change is larger than the
// largest one in the steady burst before it (no snap).
func checkJoin() {
    let settle = Double(num(dict(spec["timing"])["settleMs"])) / 1000
    for tier in tiers {
        func change(_ t: Double) -> Int {
            let a = markerPixels(tier: tier, size: 128, motion: .burst(t)), b = markerPixels(tier: tier, size: 128, motion: .burst(t + burstFrameS))
            return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        let steady = stride(from: 1.0, to: burstS - settle, by: burstFrameS).map(change).max()!
        let join = stride(from: burstS - settle - burstFrameS, to: burstS + burstFrameS, by: burstFrameS).map(change).max()!
        report.append("burst to ambient join @128 \(tier): largest frame change in settle \(join) vs steady burst \(steady) \(join <= steady ? "PASS" : "FAIL")")
    }
}

// WCAG 2.3.1 general flash. A transition is a relative-luminance change of at least 0.1 from the last
// extreme with the darker side below 0.8; a flash is a pair of them. WCAG measures flashing areas, not
// single pixels, so the normative probe is the mean luminance of every flash cell (ambient.accessibility,
// a square of flashCellPt on a half-cell grid); single pixels are reported for information, since a
// moving 1 pt rim alone turns a pixel twice per pass. Drawn over the panel background without the mascot
// (worst case: the mascot only covers marker pixels). Timelines: a new burst at timing.fps that settles
// into two ambient loops at ambient.fps, and two no-burst ambient loops.
func checkFlashes() {
    let access = dict(ambient["accessibility"])
    let limit = Int(num(access["maxFlashesPerS"])), cellPt = num(access["flashCellPt"])
    func linear(_ c: Int) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    let lut = (0..<256).map(linear)
    let timelines: [(name: String, frames: [(Double, Motion)])] = [
        ("burst+ambient", Array(stride(from: 0.0, to: burstS, by: burstFrameS)).map { ($0, Motion.burst($0)) }
            + Array(stride(from: burstS, to: burstS + 2 * loopS, by: ambientFrameS)).map { ($0, Motion.burst($0)) }),
        ("ambient", Array(stride(from: 0.0, to: 2 * loopS, by: ambientFrameS)).map { ($0, Motion.ambientLoop($0)) }),
    ]
    /// Most flashes any probe shows in a 1 s window over the timeline.
    func worstFlashes(_ series: [[Double]], times: [Double]) -> Int {
        var worst = 0
        for probe in series.indices {
            var extreme = series[probe][0], direction = 0
            var turns: [Double] = []
            for (k, l) in series[probe].enumerated().dropFirst() {
                let e = extreme
                var turned = 0
                switch direction {
                case 1: if l > e { extreme = l } else if e - l >= 0.1 && l < 0.8 { turned = -1 }
                case -1: if l < e { extreme = l } else if l - e >= 0.1 && e < 0.8 { turned = 1 }
                default: if abs(l - e) >= 0.1 && min(l, e) < 0.8 { turned = l > e ? 1 : -1 }
                }
                guard turned != 0 else { continue }
                direction = turned; extreme = l
                turns.append(times[k])
                worst = max(worst, turns.filter { $0 > times[k] - 1 + 1e-9 }.count / 2)
            }
        }
        return worst
    }
    for size in [64, 128, 256] {
        // At most 1 pt per sample. Cell side in samples; one sample is 256/side canvas units.
        let side = max(128, size)
        let samplePt = 256 / CGFloat(side) * CGFloat(size) / 256
        let cell = max(1, Int((cellPt / samplePt).rounded())), step = max(1, cell / 2)
        for appearance in appearances {
            for tier in tiers {
                var parts: [String] = []
                var pass = true
                for timeline in timelines {
                    var pixels = [[Double]](repeating: [], count: side * side)
                    var cells: [[Double]] = []
                    let origins = stride(from: 0, through: side - cell, by: step).flatMap { y in stride(from: 0, through: side - cell, by: step).map { (x: $0, y: y) } }
                    cells = [[Double]](repeating: [], count: origins.count)
                    for (_, motion) in timeline.frames {
                        let px = markerPixels(tier: tier, size: size, motion: motion, appearance: appearance, side: side,
                                              background: backgrounds[appearance]!)
                        var lum = [Double](repeating: 0, count: side * side)
                        for i in 0..<(side * side) {
                            lum[i] = 0.2126 * lut[Int(px[i * 4])] + 0.7152 * lut[Int(px[i * 4 + 1])] + 0.0722 * lut[Int(px[i * 4 + 2])]
                            pixels[i].append(lum[i])
                        }
                        for (n, o) in origins.enumerated() {
                            var sum = 0.0
                            for y in o.y..<(o.y + cell) { for x in o.x..<(o.x + cell) { sum += lum[y * side + x] } }
                            cells[n].append(sum / Double(cell * cell))
                        }
                    }
                    let times = timeline.frames.map(\.0)
                    let areaWorst = worstFlashes(cells, times: times), pixelWorst = worstFlashes(pixels, times: times)
                    pass = pass && areaWorst <= limit
                    parts.append("\(timeline.name) \(areaWorst)/s (single pixel \(pixelWorst)/s)")
                }
                report.append("flashes @\(size) \(appearance) \(tier): \(parts.joined(separator: ", ")) per \(Int(cellPt)) pt cell, limit \(limit)/s \(pass ? "PASS" : "FAIL")")
            }
        }
    }
}

// A third argument "checks" skips the previews and runs only the checks.
let checksOnly = args.count == 4 && args[3] == "checks"
for size in sizes where !checksOnly {
    for appearance in appearances {
        writePNG(sheet(size: size, appearance: appearance), "incident-\(size)-\(appearance).png")
        writeGIF(ambientGIF(size: size, appearance: appearance, skin: "mona-pet-v1"), "ambient-\(size)-\(appearance).gif")
    }
}
if !checksOnly { writePNG(sheet(size: 128, appearance: "light", annotate: true), "incident-128-light-keepout.png") }
if !checksOnly { writeGIF(joinGIF(size: 128, appearance: "light"), "join-128-light.gif") }
for appearance in appearances where !checksOnly {
    writeGIF(ambientGIF(size: 128, appearance: appearance, skin: "little-chris-v1"), "ambient-128-\(appearance)-little-chris.gif")
}
checkKeepOut()
checkFadeIn()
checkSirenSVG()
checkFlameTips()
checkLoopSeam()
checkJoin()
checkFlashes()
let text = ([
    "Design previews of incident-marker.json drawn with CoreGraphics behind the real incident helmet loop (incident-idle).",
    "Not native MascotView renders; labels (DEMO/count) are not drawn.",
    "incident-<size>-<appearance>.png: rows minor, major, critical; columns static, burst 0.05 s (mid fade-in), burst 1.2 s, ambient 0.6 s, ambient 1.8 s.",
    "ambient-<size>-<appearance>.gif: one 2.4 s ambient loop at 10 fps, tiers left to right (256 pt at 1x). join-128-light.gif: a new incident's 6 s burst (shown at 15 fps), then one ambient loop.",
] + written + report).joined(separator: "\n") + "\n"
try text.write(to: outDir.appendingPathComponent("preview-report.txt"), atomically: true, encoding: .utf8)
print(text)
