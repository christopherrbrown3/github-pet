import CoreGraphics
import GitHubPetCore

/// CoreGraphics drawing of the incident marker (#37, #179) in the 256-unit art canvas (top-left origin,
/// y down), transcribed from `drawMarker` in docs/design/incidents/render-incident-preview.swift. Fixed-date
/// snapshots draw the shared model with `draw`; the live Core Animation tree (`IncidentMarkerLayers`)
/// pre-renders its images from the same pieces, so both show the same marker.
enum IncidentMarkerDrawing {
    enum Appearance: String { case light, dark }

    static func color(_ token: String, _ appearance: Appearance, alpha: Double = 1,
                      spec: IncidentMarkerSpec = .standard) -> CGColor {
        let palette = appearance == .dark ? spec.palette.dark : spec.palette.light
        guard let entry = palette[token], let rgb = entry.rgb else { return CGColor(gray: 0, alpha: 0) }
        return CGColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: entry.alpha * alpha)
    }

    static func domePath(spec: IncidentMarkerSpec = .standard) -> CGPath {
        let d = spec.siren.dome.rect, r = CGRect(x: d[0], y: d[1], width: d[2], height: d[3]), top = spec.siren.dome.topRadius
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + top))
        path.addArc(center: CGPoint(x: r.midX, y: r.minY + top), radius: top, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.closeSubpath()
        return path
    }

    /// The feathered sweep wedge pointing at `angle` degrees, at `alpha`.
    static func drawSweep(_ ctx: CGContext, angle: Double, alpha: Double, appearance: Appearance,
                          spec: IncidentMarkerSpec = .standard) {
        let sweep = spec.beaconSweep, center = CGPoint(x: sweep.center[0], y: sweep.center[1])
        let (width, feather, steps) = (sweep.widthDeg, sweep.edgeFeatherDeg, 24)
        for i in 0..<steps {
            let a0 = angle - width / 2 - feather + (width + 2 * feather) * Double(i) / Double(steps)
            let a1 = angle - width / 2 - feather + (width + 2 * feather) * Double(i + 1) / Double(steps)
            let edge = min(1, max(0, (width / 2 + feather - abs((a0 + a1) / 2 - angle)) / feather))
            ctx.saveGState()
            ctx.move(to: center)
            ctx.addArc(center: center, radius: sweep.radius, startAngle: a0 * .pi / 180, endAngle: a1 * .pi / 180, clockwise: false)
            ctx.closePath()
            ctx.clip()
            let tint = color("incident.beacon", appearance, alpha: alpha * edge, spec: spec)
            let gradient = CGGradient(colorsSpace: nil, colors: [tint, tint.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: sweep.radius, options: [])
            ctx.restoreGState()
        }
    }

    /// One three-lobe puff centred at (cx, cy) with radius r.
    static func drawPuff(_ ctx: CGContext, cx: Double, cy: Double, r: Double, alpha: Double, appearance: Appearance,
                         spec: IncidentMarkerSpec = .standard) {
        let smoke = spec.smoke
        let tint = color(smoke.color, appearance, alpha: alpha, spec: spec)
        for lobe in smoke.puffCluster {
            let lr = r * lobe.rScale, c = CGPoint(x: cx + lobe.dx * r, y: cy + lobe.dy * r)
            let gradient = CGGradient(colorsSpace: nil, colors: [tint, tint, tint.copy(alpha: 0)!] as CFArray,
                                      locations: [0, smoke.softEdgeStart, 1])!
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: lr, options: [])
        }
    }

    static func drawGlow(_ ctx: CGContext, alpha: Double, radius: Double, appearance: Appearance,
                         spec: IncidentMarkerSpec = .standard) {
        let c = CGPoint(x: spec.siren.glow.center[0], y: spec.siren.glow.center[1])
        let tint = color("incident.beacon", appearance, alpha: alpha, spec: spec)
        let gradient = CGGradient(colorsSpace: nil, colors: [tint, tint.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
    }

    /// The dome gradient and band (under the lamp).
    static func drawDome(_ ctx: CGContext, appearance: Appearance, spec: IncidentMarkerSpec = .standard) {
        let dome = domePath(spec: spec), r = dome.boundingBoxOfPath
        ctx.saveGState()
        ctx.addPath(dome)
        ctx.clip()
        let gradient = CGGradient(colorsSpace: nil, colors: [color("incident.siren.dome", appearance, spec: spec),
                                                             color("incident.siren.domeShade", appearance, spec: spec)] as CFArray,
                                  locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        let b = spec.siren.dome.band.rect
        ctx.setFillColor(color("incident.siren.domeShade", appearance, spec: spec))
        ctx.fill(CGRect(x: b[0], y: b[1], width: b[2], height: b[3]))
        ctx.restoreGState()
    }

    /// The soft lamp highlight inside the dome.
    static func drawLamp(_ ctx: CGContext, alpha: Double, appearance: Appearance, spec: IncidentMarkerSpec = .standard) {
        let lamp = spec.ambient.siren.lamp, c = CGPoint(x: lamp.center[0], y: lamp.center[1])
        ctx.saveGState()
        ctx.addPath(domePath(spec: spec))
        ctx.clip()
        let tint = color(lamp.token, appearance, alpha: alpha, spec: spec)
        let gradient = CGGradient(colorsSpace: nil, colors: [tint, tint, tint.copy(alpha: 0)!] as CFArray,
                                  locations: [0, lamp.softEdgeStart, 1])!
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: lamp.radius, options: [])
        ctx.restoreGState()
    }

    /// Gloss, dome outline and base (over the lamp).
    static func drawSirenTop(_ ctx: CGContext, unitsPerPoint: Double, appearance: Appearance, spec: IncidentMarkerSpec = .standard) {
        let siren = spec.siren, dome = domePath(spec: spec), g = siren.gloss.ellipse
        ctx.saveGState()
        ctx.addPath(dome)
        ctx.clip()
        ctx.setFillColor(color("incident.siren.gloss", appearance, spec: spec))
        ctx.fillEllipse(in: CGRect(x: g.cx - g.rx, y: g.cy - g.ry, width: 2 * g.rx, height: 2 * g.ry))
        ctx.restoreGState()
        ctx.addPath(dome)
        ctx.setStrokeColor(color("incident.siren.outline", appearance, spec: spec))
        ctx.setLineWidth(max(siren.outline.widthUnits, siren.outline.minWidthPt * unitsPerPoint))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        let b = siren.base.rect
        let base = CGPath(roundedRect: CGRect(x: b[0], y: b[1], width: b[2], height: b[3]),
                          cornerWidth: siren.base.cornerRadius, cornerHeight: siren.base.cornerRadius, transform: nil)
        ctx.addPath(base)
        ctx.setFillColor(color("incident.siren.base", appearance, spec: spec))
        ctx.fillPath()
        ctx.addPath(base)
        ctx.strokePath()
    }

    /// The whole marker for `params`, into a context already in canvas units (y down). Flames and siren
    /// fade as one composited layer, so nested fills never show through mid-fade; sweep and smoke fade per
    /// piece (alpha × envelope), as in design's drawMarker and the live tree.
    static func draw(_ ctx: CGContext, tier: IncidentMarker.Tier, artSide: Double, params m: IncidentMarker.Params,
                     appearance: Appearance, spec: IncidentMarkerSpec = .standard) {
        let unitsPerPoint = 256 / artSide
        let layers = IncidentMarker.layers(tier, spec: spec)
        func group(_ layer: IncidentMarker.Layer, _ body: () -> Void) {
            let opacity = m.opacity(layer)
            guard layers.contains(layer), opacity > 0 else { return }
            ctx.saveGState()
            ctx.setAlpha(opacity)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            body()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        if layers.contains(.beaconSweep) {
            drawSweep(ctx, angle: m.beaconAngle, alpha: m.beaconAlpha * m.opacity(.beaconSweep), appearance: appearance, spec: spec)
        }
        if layers.contains(.smoke) {
            for puff in m.puffs where puff.alpha > 0 {
                drawPuff(ctx, cx: puff.cx, cy: puff.cy, r: puff.r, alpha: puff.alpha * m.opacity(.smoke), appearance: appearance, spec: spec)
            }
        }
        group(.flames) {
            for (index, layer) in IncidentMarker.flameLayers(artSide: artSide, spec: spec).enumerated() where index < m.flames.count {
                let path = IncidentMarker.flamePath(tier: tier, artSide: artSide, layer: layer, shapes: m.flames[index], spec: spec)
                ctx.addPath(path)
                ctx.setFillColor(color(layer.token, appearance, spec: spec))
                ctx.fillPath()
                if index == 0 {
                    ctx.addPath(path)
                    ctx.setStrokeColor(color(spec.flames.rim.token, appearance, spec: spec))
                    ctx.setLineWidth(spec.flames.rim.widthPt * unitsPerPoint)
                    ctx.strokePath()
                }
            }
        }
        group(.siren) {
            drawGlow(ctx, alpha: m.glowAlpha, radius: m.glowRadius, appearance: appearance, spec: spec)
            drawDome(ctx, appearance: appearance, spec: spec)
            if m.lampAlpha > 0 { drawLamp(ctx, alpha: m.lampAlpha, appearance: appearance, spec: spec) }
            drawSirenTop(ctx, unitsPerPoint: unitsPerPoint, appearance: appearance, spec: spec)
        }
    }
}
