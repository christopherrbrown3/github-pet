import CoreGraphics
import Foundation
import ImageIO

struct InputError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Color {
    let luminance: Double
    let redScore: Double
    let saturated: Bool

    static let linear = (0...255).map { value -> Double in
        let s = Double(value) / 255
        return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
    }

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        let (r, g, b) = (Self.linear[Int(r)], Self.linear[Int(g)], Self.linear[Int(b)])
        luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        redScore = 320 * max(0, r - g - b)
        saturated = r > 0 && r >= 0.8 * (r + g + b)
    }
}

struct Summary {
    var maxGeneralFlashes = 0
    var maxRedFlashes = 0
    var maxFlashingFieldFraction = 0.0
    var maxOverLimitFieldFraction = 0.0
    var passes: Bool { maxOverLimitFieldFraction <= 0.25 }
}

func count(_ events: [Int], startingAt start: Int, endingBefore end: Int) -> Int {
    var pending = 0
    var flashes = 0
    for index in start..<end {
        let direction = events[index % events.count]
        guard direction != 0 else { continue }
        if direction == -pending {
            flashes += 1
            pending = 0
        } else {
            pending = direction
        }
    }
    return flashes
}

func analyze(_ frames: [[Color]], fps: Double, area: Double, loop: Bool) -> Summary {
    let transitionCount = loop ? frames.count : frames.count - 1
    let windowLength = Int(ceil(fps))
    var affected = Array(repeating: 0, count: transitionCount)
    var flashing = affected
    var summary = Summary()
    for pixel in frames[0].indices {
        var general = Array(repeating: 0, count: transitionCount)
        var red = general
        for index in general.indices {
            let before = frames[index][pixel]
            let after = frames[(index + 1) % frames.count][pixel]
            let delta = after.luminance - before.luminance
            if abs(delta) >= 0.1 && min(before.luminance, after.luminance) < 0.8 {
                general[index] = delta > 0 ? 1 : -1
            }
            let redDelta = after.redScore - before.redScore
            if abs(redDelta) >= 20 && (before.saturated || after.saturated) {
                red[index] = redDelta > 0 ? 1 : -1
            }
        }
        guard general.contains(where: { $0 != 0 }) || red.contains(where: { $0 != 0 }) else { continue }
        for start in general.indices {
            let end = loop ? start + windowLength : min(transitionCount, start + windowLength)
            let generalCount = count(general, startingAt: start, endingBefore: end)
            let redCount = count(red, startingAt: start, endingBefore: end)
            summary.maxGeneralFlashes = max(summary.maxGeneralFlashes, generalCount)
            summary.maxRedFlashes = max(summary.maxRedFlashes, redCount)
            if max(generalCount, redCount) > 0 { flashing[start] += 1 }
            if max(generalCount, redCount) > 3 { affected[start] += 1 }
        }
    }
    summary.maxOverLimitFieldFraction = Double(affected.max() ?? 0)
        / Double(frames[0].count) * area / (341 * 256)
    summary.maxFlashingFieldFraction = Double(flashing.max() ?? 0)
        / Double(frames[0].count) * area / (341 * 256)
    return summary
}

func readPNG(_ url: URL) throws -> (Int, Int, [Color]) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetType(source) as String? == "public.png",
          CGImageSourceGetCount(source) == 1,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw InputError("Expected a single PNG image at \(url.path)")
    }
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { throw InputError("Unable to decode \(url.path)") }
    let pixels = try stride(from: 0, to: bytes.count, by: 4).map { index in
        guard bytes[index + 3] == 255 else {
            throw InputError("Composite \(url.lastPathComponent) over its display background first")
        }
        return Color(bytes[index], bytes[index + 1], bytes[index + 2])
    }
    return (width, height, pixels)
}

func selfTest() throws {
    let black = Color(0, 0, 0)
    let white = Color(255, 255, 255)
    let red = Color(100, 0, 0)
    func blink(_ steps: Int, color: Color = white, pixels: Int = 8) -> [[Color]] {
        [Array(repeating: black, count: 8),
         Array(repeating: color, count: pixels) + Array(repeating: black, count: 8 - pixels)]
            .flatMap { Array(repeating: $0, count: steps) }
    }
    let edge = (0...8).flatMap { x in
        Array(repeating: (0..<8).map { $0 < x ? white : black }, count: 5)
    }
    let cases: [(String, [[Color]], Bool, Int, Int, Bool)] = [
        ("2 Hz full-frame", blink(10), true, 2, 0, true),
        ("4 Hz full-frame", blink(5), true, 4, 0, false),
        ("4 Hz red", blink(5, color: red), true, 0, 4, false),
        ("moving edge", edge, true, 1, 0, true),
        ("5 Hz small area", blink(4, pixels: 1), true, 5, 0, true),
        ("4 Hz single cycle without seam", blink(5), false, 0, 0, true)
    ]
    for (name, frames, loop, general, red, passes) in cases {
        let result = analyze(frames, fps: 40, area: 341 * 256, loop: loop)
        guard result.maxGeneralFlashes == general, result.maxRedFlashes == red,
              result.passes == passes else { throw InputError("Self-test failed for \(name): \(result)") }
        print("PASS \(name) (general \(general), red \(red), field \(result.maxOverLimitFieldFraction), expected \(passes ? "pass" : "fail"))")
    }
}

do {
    var args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        try selfTest()
        exit(0)
    }
    let loop = args.last == "--loop"
    if loop { args.removeLast() }
    guard args.count == 4, let fps = Double(args[1]), fps > 0, fps <= 1000,
          let width = Double(args[2]), let height = Double(args[3]),
          width.isFinite, height.isFinite, width > 0, height > 0,
          (width * height).isFinite else {
        throw InputError("Usage: swift flash-check.swift DIRECTORY FPS WIDTH_POINTS HEIGHT_POINTS [--loop]\n       swift flash-check.swift --self-test")
    }
    let folder = URL(fileURLWithPath: args[0], isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                            options: .skipsHiddenFiles)
        .filter { $0.pathExtension.lowercased() == "png" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard let first = files.first else { throw InputError("No PNG frames found") }
    let (columns, rows, initial) = try readPNG(first)
    var frames = [initial]
    for file in files.dropFirst() {
        let (w, h, pixels) = try readPNG(file)
        guard w == columns, h == rows else { throw InputError("Frame dimensions differ at \(file.path)") }
        frames.append(pixels)
    }
    let result = analyze(frames, fps: fps, area: width * height, loop: loop)
    let json: [String: Any] = [
        "maxGeneralFlashes": result.maxGeneralFlashes,
        "maxRedFlashes": result.maxRedFlashes,
        "maxFlashingFieldFraction": result.maxFlashingFieldFraction,
        "maxOverLimitFieldFraction": result.maxOverLimitFieldFraction,
        "passes": result.passes
    ]
    let data = try JSONSerialization.data(withJSONObject: json, options: .sortedKeys)
    print(String(decoding: data, as: UTF8.self))
    let line = String(format: "%@: max %d general, %d red; over-limit area %.2f%% of reference field\n",
                      result.passes ? "PASS" : "FAIL", result.maxGeneralFlashes, result.maxRedFlashes,
                      100 * result.maxOverLimitFieldFraction)
    FileHandle.standardError.write(Data(line.utf8))
    exit(result.passes ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}
