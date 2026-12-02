// #179 flash check per 8 pt cell on exported frames (the design probe's method, render-incident-preview.swift
// checkFlashes, on PNG frames instead of its own drawing). A general transition is a relative-luminance change of at
// least 0.1 from the last extreme with the darker side below 0.8; a red transition is a change of at least 20 in
// 320 * max(0, R - G - B) (linear) from the last extreme with either side saturated red (R >= 0.8 * (R + G + B)). A
// flash is a pair of transitions. Each probe is the mean linear colour of a cellPt square on a half-cell grid.
// Prints the most flashes any cell shows in a 1 s window (per pixel, flash-check.swift checks the composites).
//
//   swift scripts/incident-marker-flash-cells.swift DIRECTORY FPS PX_PER_PT [--loop] [--cell-pt 8] [--step-px N] [--origin-px X,Y]
//
// The grid starts at --origin-px (default 0,0: the frame's top left) with steps of --step-px (default half a cell).
// --step-px 1 checks every cell placement; a coarser grid can miss a cell that straddles two of its cells. The export's
// manifest gives each case's artOriginPx: the design probe's grid starts there (render-incident-preview.swift).
//
// DIRECTORY holds one case's frames (sorted by name, sampled at FPS). --loop plays the frames twice, seam included.
// Use the export's -marker cases: the marker over the panel background, as the design probe measures it.
import CoreGraphics
import Foundation
import ImageIO

struct Sample { var value: Float; var saturated = false }

let lut = (0..<256).map { c -> Double in let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

func pixels(_ url: URL) -> (Int, Int, [UInt8]) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("cannot read \(url.path)")
    }
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] != 255 { fatalError("\(url.lastPathComponent) is not opaque") }
    return (w, h, bytes)
}

/// Most flashes any probe shows in a 1 s window; `qualifies` decides whether the change from the last extreme is a transition.
func worstFlashes(_ series: [[Sample]], times: [Double], qualifies: (Sample, Sample) -> Bool) -> Int {
    var worst = 0
    for probe in series {
        var extreme = probe[0], direction = 0
        var turns: [Double] = []
        for (k, l) in probe.enumerated().dropFirst() {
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

var args = Array(CommandLine.arguments.dropFirst())
var cellPt = 8.0
if let i = args.firstIndex(of: "--cell-pt"), i + 1 < args.count, let v = Double(args[i + 1]) { cellPt = v; args.removeSubrange(i...(i + 1)) }
var stepPx: Int?, origin = (x: 0, y: 0)
if let i = args.firstIndex(of: "--step-px"), i + 1 < args.count, let v = Int(args[i + 1]), v > 0 { stepPx = v; args.removeSubrange(i...(i + 1)) }
if let i = args.firstIndex(of: "--origin-px"), i + 1 < args.count {
    let parts = args[i + 1].split(separator: ",").compactMap { Int($0) }
    if parts.count == 2 { origin = (parts[0], parts[1]) }
    args.removeSubrange(i...(i + 1))
}
let loop = args.contains("--loop")
args.removeAll { $0 == "--loop" }
guard args.count == 3, let fps = Double(args[1]), fps > 0, let pxPerPt = Double(args[2]), pxPerPt > 0 else {
    FileHandle.standardError.write(Data("usage: incident-marker-flash-cells.swift DIRECTORY FPS PX_PER_PT [--loop] [--cell-pt 8]\n".utf8))
    exit(2)
}
let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: args[0]), includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !files.isEmpty else { FileHandle.standardError.write(Data("no frames\n".utf8)); exit(2) }
let (width, height, _) = pixels(files[0])
let cell = max(1, Int((cellPt * pxPerPt).rounded())), step = stepPx ?? max(1, cell / 2)
let origins = stride(from: origin.y, through: height - cell, by: step).flatMap { y in
    stride(from: origin.x, through: width - cell, by: step).map { (x: $0, y: y) }
}
var cells = [[Sample]](repeating: [], count: origins.count), redCells = cells
for file in files {
    let (w, h, px) = pixels(file)
    guard w == width, h == height else { fatalError("frame size differs at \(file.lastPathComponent)") }
    var rgb = [(Double, Double, Double)](repeating: (0, 0, 0), count: w * h)
    for i in 0..<(w * h) {
        rgb[i] = (lut[Int(px[i * 4])], lut[Int(px[i * 4 + 1])], lut[Int(px[i * 4 + 2])])
    }
    for (n, o) in origins.enumerated() {
        var r = 0.0, g = 0.0, b = 0.0
        for y in o.y..<(o.y + cell) { for x in o.x..<(o.x + cell) { let c = rgb[y * w + x]; r += c.0; g += c.1; b += c.2 } }
        let count = Double(cell * cell)
        (r, g, b) = (r / count, g / count, b / count)
        cells[n].append(Sample(value: Float(0.2126 * r + 0.7152 * g + 0.0722 * b)))
        redCells[n].append(Sample(value: Float(320 * max(0, r - g - b)), saturated: r > 0 && r >= 0.8 * (r + g + b)))
    }
}
if loop {
    cells = cells.map { $0 + $0 }; redCells = redCells.map { $0 + $0 }
}
let times = (0..<cells[0].count).map { Double($0) / fps }
let general = worstFlashes(cells, times: times) { abs($0.value - $1.value) >= 0.1 && min($0.value, $1.value) < 0.8 }
let red = worstFlashes(redCells, times: times) { abs($0.value - $1.value) >= 20 && ($0.saturated || $1.saturated) }
let json: [String: Any] = ["frames": files.count, "fps": fps, "cellPx": cell, "stepPx": step, "originPx": [origin.x, origin.y],
                           "maxGeneralPerCell": general, "maxRedPerCell": red, "designLimit": 2, "passes": general <= 2 && red <= 2]
print(String(decoding: try JSONSerialization.data(withJSONObject: json, options: .sortedKeys), as: UTF8.self))
exit(general <= 2 && red <= 2 ? 0 : 1)
