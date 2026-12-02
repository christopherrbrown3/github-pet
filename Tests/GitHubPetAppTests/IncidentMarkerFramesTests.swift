import AppKit
import Foundation
import ImageIO
import Testing
@testable import GitHubPetCore
@testable import GitHubPet

/// #179 QA frame export (`incident-marker-frames`): the native Core Animation presentation, sampled on a frozen
/// layer clock, matches the shared model at the same instants; frames are repeatable; the hook is dev-only.
@Suite(.serialized) @MainActor struct IncidentMarkerFramesTests {
    private func context(_ params: [String: Any]) -> QAScenarioRunner.Context {
        QAScenarioRunner.Context(step: .init(action: "incident-marker-frames", label: "frames", params: params), model: nil, plan: nil)
    }

    private func frames(_ script: IncidentMarkerFrames.Script, size: CGFloat = 256, appearance: IncidentMarkerDrawing.Appearance = .light,
                        fps: Double, scale: CGFloat = 1) throws -> (layout: MascotLayout, frames: [[UInt8]]) {
        let layout = MascotLayout(artSide: size)
        var result: [[UInt8]] = []
        try IncidentMarkerFrames.render(script, layout: layout, scale: scale, appearance: appearance, fps: fps, helmet: nil) { _, png in
            let data = try QAOutputDirectory.validatedPNG(png)
            let image = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil))
            result.append(Self.rgba(image.width, image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) })
        }
        return (layout, result)
    }

    /// The marker drawn from the model with CoreGraphics over the export's background, clipped as in the panel.
    private func reference(_ layout: MascotLayout, tier: IncidentMarker.Tier, params: IncidentMarker.Params,
                           appearance: IncidentMarkerDrawing.Appearance = .light, scale: CGFloat = 1) -> [UInt8] {
        let size = layout.panelSize, bg = IncidentMarkerFrames.backgrounds[appearance]!
        return Self.rgba(Int((size.width * scale).rounded(.up)), Int((size.height * scale).rounded(.up))) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(CGColor(srgbRed: bg.0, green: bg.1, blue: bg.2, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            let art = layout.artFrame
            ctx.clip(to: IncidentMarker.frame(in: layout))
            ctx.translateBy(x: art.minX, y: art.maxY)
            ctx.scaleBy(x: art.width / 256, y: -art.width / 256)
            IncidentMarkerDrawing.draw(ctx, tier: tier, artSide: Double(layout.artSide), params: params, appearance: appearance)
        }
    }

    private static func rgba(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            draw(ctx)
        }
        return pixels
    }

    private func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        #expect(a.count == b.count)
        return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    /// Ambient on its 0.1 s keyframes, over the loop seam, is the model's ambient.
    @Test func ambientFramesAreTheModelAtEachKeyframe() throws {
        let script = try #require(IncidentMarkerFrames.scripts(try .init(context(["timeline": "loop"])), tier: .critical,
                                                              helmetFrames: 1, mascot: false).first)
        let (layout, shown) = try frames(script, fps: 10)
        #expect(shown.count == 24)
        for k in [0, 7, 23] {
            let model = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: Double(k) / 10))
            let wrong = IncidentMarker.params(tier: .critical, artSide: 256, motion: .ambient(u: Double(k) / 10 + 0.3))
            // Sprite vs vector rasterisation leaves < 1/255 on average; another instant is several times that.
            let right = meanDifference(shown[k], reference(layout, tier: .critical, params: model))
            #expect(right < 1 && 3 * right < meanDifference(shown[k], reference(layout, tier: .critical, params: wrong)), "u \(Double(k) / 10)")
        }
        #expect(meanDifference(shown[0], shown[5]) > 0.3, "the frames move")
    }

    /// A new incident's burst while the layers fade in (group opacity), at 128 pt and 2x.
    @Test func burstFramesFadeInAsTheModel() throws {
        let script = try #require(IncidentMarkerFrames.scripts(try .init(context(["timeline": "join"])), tier: .critical,
                                                              helmetFrames: 1, mascot: false).first)
        let (layout, shown) = try frames(script, size: 128, appearance: .dark, fps: 30, scale: 2)
        let all = Set(IncidentMarker.Layer.allCases)
        // Shown at 0.5 s; the burst starts on the next keyframe 0.1 s later (u0 = 0.1).
        let empty = Set(stride(from: 0, to: shown[14].count, by: 4).map { shown[14][$0] })
        #expect(empty.count == 1, "nothing but the background before the marker shows")
        for k in [19, 22, 25, 120] {
            let age = Double(k) / 30 - 0.6
            let model = IncidentMarker.params(tier: .critical, artSide: 128, motion: .burst(age: age, u0: 0.1, fading: all))
            let right = meanDifference(shown[k], reference(layout, tier: .critical, params: model, appearance: .dark, scale: 2))
            #expect(right < 1, "age \(age)")
            if k == 19 {
                // Mid-fade: the group opacities are presented, not the opaque layers.
                let opaque = IncidentMarker.params(tier: .critical, artSide: 128, motion: .burst(age: age, u0: 0.1, fading: []))
                #expect(5 * right < meanDifference(shown[k], reference(layout, tier: .critical, params: opaque, appearance: .dark, scale: 2)))
            }
        }
    }

    @Test func framesAreRepeatable() throws {
        let script = IncidentMarkerFrames.escalation()
        let a = try frames(script, size: 64, fps: 15, scale: 2).frames, b = try frames(script, size: 64, fps: 15, scale: 2).frames
        #expect(a.count == Int((script.duration * 15).rounded(.down)) && a == b)
    }

    @Test func requestIsValidatedAndRefusedUnderTheProductionBundle() throws {
        let request = try IncidentMarkerFrames.Request(context([:]))
        #expect(request.skins.count == 2 && request.sizes == [64, 128, 256] && request.tiers.count == 3 && request.fps == 30)
        #expect(request.composite && !request.markerOnly && request.scale == nil)
        #expect(throws: (any Error).self) { try IncidentMarkerFrames.Request(context(["size": "512"])) }
        #expect(throws: (any Error).self) { try IncidentMarkerFrames.Request(context(["fps": 500])) }
        let saved = IncidentMarkerFrames.bundleIdentifier
        defer { IncidentMarkerFrames.bundleIdentifier = saved }
        IncidentMarkerFrames.bundleIdentifier = { LaunchOptions.productionBundleID }
        #expect(throws: (any Error).self) { try IncidentMarkerFrames.Request(context([:])) }
        IncidentMarkerFrames.bundleIdentifier = { LaunchOptions.productionBundleID + ".qa" }
        #expect(throws: Never.self) { try IncidentMarkerFrames.Request(context([:])) }
        #expect(QAScenarioRunner.isRunnerFile("step-01-frames-mona-pet-v1-256-light-critical-loop-f0-f0071.png"))
        #expect(QAScenarioRunner.isRunnerFile("step-01-frames-frames.json"))
    }
}
