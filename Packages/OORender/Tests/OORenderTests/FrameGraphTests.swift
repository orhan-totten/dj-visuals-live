import Foundation
import Metal
import OOCore
@testable import OORender
import Testing

@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil ||
                            ProcessInfo.processInfo.environment["ONONE_REQUIRE_METAL"] == "1",
                            "This suite needs a Metal device"))
struct FrameGraphTests {
    private static let context = Result {
        let device = try #require(MTLCreateSystemDefaultDevice(), "No Metal device is accessible")
        return try RenderPipelines(device: device, outputPixelFormat: .rgba16Float)
    }

    private func makeRenderer(_ look: RenderLook, width: Int = 8, height: Int = 4)
        throws -> (MetalFrameGraph, OffscreenRenderer) {
        let pipelines = try Self.context.get()
        let graph = try MetalFrameGraph(pipelines: pipelines, program: look)
        let renderer = try OffscreenRenderer(device: pipelines.device, width: width, height: height, graph: graph)
        return (graph, renderer)
    }

    private func patterns() throws -> (RenderScene, RenderScene, GlobalEffects) {
        let device = try Self.context.get().device
        let a = TestPattern(device: device) { x, _, width, _ in
            x < width / 2 ? SIMD4(0.2, 0.35, 0.4, 1) : SIMD4(0.4, 0.25, 0.2, 1)
        }
        let b = TestPattern(device: device, color: SIMD4(0.6, 0.45, 0.2, 1))
        var effects = GlobalEffects()
        effects.autoExposure = false
        return (RenderScene(a), RenderScene(b), effects)
    }

    @Test func deckGeometryColourOverlayAndFadeGoldens() throws {
        let (a, b, fx) = try patterns()
        let (graph, renderer) = try makeRenderer(RenderLook(a: a, b: b, mix: .manual(0.5), effects: fx))
        graph.flashLimitMode = .off
        let time = OffscreenTimeline()
        try renderer.render(time.frame(0)).expectGold("deck-mix")
        graph.program.mix = .off
        graph.program.effects.symmetry = 1
        try renderer.render(time.frame(1)).expectGold("mirror-neutral-colour")
        graph.program.effects.symmetry = 0
        graph.program.effects.invert = true
        let device = try Self.context.get().device
        let overlay = TestPattern(device: device, color: SIMD4(0.4, 0.8, 0.2, 0.5))
        graph.program.overlays = [try overlay.overlay(width: 8, height: 4)]
        try renderer.render(time.frame(2)).expectGold("invert-with-overlay")
        graph.assignment = .clean
        let clean = try renderer.render(time.frame(3))
        #expect(abs(clean[0, 0].x - 0.8) < 0.005)
        graph.program.effects.invert = false
        graph.program.effects.blackout = 0.75
        try renderer.render(time.frame(4)).expectGold("linear-blackout")
        graph.program.effects.blackout = 1
        for fade in GlobalEffects.Fade.allCases {
            graph.program.effects.fade = fade
            #expect(try renderer.render(time.frame(5)).isBlack)
        }
    }

    @Test func allBlendModesAndManualEndpoints() throws {
        let device = try Self.context.get().device
        let a = RenderScene(TestPattern(device: device, color: SIMD4(0.2, 0.4, 0.6, 0.5)))
        let b = RenderScene(TestPattern(device: device, color: SIMD4(0.8, 0.6, 0.2, 0.75)))
        var fx = GlobalEffects()
        fx.autoExposure = false
        let (graph, renderer) = try makeRenderer(RenderLook(a: a, b: b, mix: .manual(0.5), effects: fx))
        graph.flashLimitMode = .off
        let expected: [(Look.Layer.Blend, Float)] = [
            (.mix, 0.5), (.screen, 0.84), (.add, 1), (.multiply, 0.16),
            (.over, (0.2 * 0.5 + 0.8 * 0.75 * 0.5) / 0.875),
            (.under, (0.8 * 0.75 + 0.2 * 0.5 * 0.25) / 0.875),
            (.mask, 0.8 * (0.2126 * 0.2 + 0.7152 * 0.4 + 0.0722 * 0.6) * 0.5),
            // A keyed by its luminance (0.372 → smoothstep alpha 0.361 × 0.5), then laid over B.
            (.lumaKey, (0.2 * 0.18062 + 0.8 * 0.75 * (1 - 0.18062)) / (0.18062 + 0.75 * (1 - 0.18062))),
            (.difference, 0.6),
        ]
        let time = OffscreenTimeline()
        for (index, item) in expected.enumerated() {
            graph.program.blend = item.0
            let pixel = try renderer.render(time.frame(index))[0, 0]
            #expect(abs(pixel.x - item.1) < 0.012, "Blend \(item.0): \(pixel.x)")
        }
        graph.program.mix = .manual(0)
        #expect(abs(try renderer.render(time.frame(10))[0, 0].x - 0.2) < 0.005)
        graph.program.mix = .manual(1)
        #expect(abs(try renderer.render(time.frame(11))[0, 0].x - 0.8) < 0.005)
    }

    @Test func previewTakeAndAllTransitionEndpoints() throws {
        let (a, b, fx) = try patterns()
        let timeline = OffscreenTimeline(fps: 4, bpm: 120)
        for transition in SceneTransition.allCases {
            let (graph, renderer) = try makeRenderer(RenderLook(a: a, effects: fx))
            graph.flashLimitMode = .off
            graph.preview = RenderLook(a: b, effects: fx)
            graph.assignment = .preview
            #expect(abs(try renderer.render(timeline.frame(0))[0, 0].x - 0.6) < 0.005)
            graph.assignment = .program
            graph.takePreview(TransitionSettings(transition, duration: 1))
            #expect(abs(try renderer.render(timeline.frame(0))[0, 0].x - 0.2) < 0.005)
            let middle = try renderer.render(timeline.frame(2))
            #expect(middle.isFinite && !middle.isBlack)
            if transition == .wipe { try middle.expectGold("wipe") }
            #expect(abs(try renderer.render(timeline.frame(4))[0, 0].x - 0.6) < 0.005)
            #expect(graph.program.a.scene === b.scene)
        }
    }

    @Test func feedbackSurvivesSceneChangeAndResize() throws {
        let (a, _, fx) = try patterns()
        let device = try Self.context.get().device
        let dark = RenderScene(TestPattern(device: device, color: SIMD4(0.1, 0.1, 0.1, 1)))
        let (graph, renderer) = try makeRenderer(RenderLook(a: a, effects: fx))
        graph.flashLimitMode = .off
        graph.program.effects.trails = 0.8
        let timeline = OffscreenTimeline()
        _ = try renderer.render(timeline.frame(0))
        graph.program.a = dark
        graph.resize(to: CGSize(width: 8, height: 4), scale: 0.5)
        let resized = try renderer.render(timeline.frame(1))
        #expect(abs(resized[7, 0].x - 0.32) < 0.015)
        let faded = try renderer.render(timeline.frame(2))
        #expect(abs(faded[7, 0].x - 0.256) < 0.015)
    }

    @Test func histogramAdaptsAndMediaBypassesIt() throws {
        let device = try Self.context.get().device
        let scene = TestPattern(device: device, color: SIMD4(0.18, 0.18, 0.18, 1))
        let (graph, renderer) = try makeRenderer(RenderLook(a: RenderScene(scene)))
        graph.flashLimitMode = .off
        let timeline = OffscreenTimeline(fps: 4)
        let initial = try renderer.render(timeline.frame(0))
        for index in 1..<20 { try renderer.submit(timeline.frame(index)) }
        let bright = try renderer.render(timeline.frame(20))
        #expect(bright[0, 0].x > initial[0, 0].x + 0.15)
        graph.program.a.bypassAutoExposure = true
        #expect(abs(try renderer.render(timeline.frame(21))[0, 0].x - 0.18) < 0.005)
    }

    @Test func strictStrobeAt128BPMAndSaturatedRedAreLimited() throws {
        let device = try Self.context.get().device
        let gray = RenderScene(TestPattern(device: device, color: SIMD4(0.2126, 0.2126, 0.2126, 1)))
        var fx = GlobalEffects()
        fx.autoExposure = false
        fx.strobe = .sixteenth
        let timeline = OffscreenTimeline(fps: 60, bpm: 128)
        let (graph, renderer) = try makeRenderer(RenderLook(a: gray, effects: fx))
        var previous = true
        var flashes: [Double] = []
        for index in 0..<180 {
            let frame = timeline.frame(index)
            let image = try renderer.render(frame)
            let white = image[0, 0].x > 0.8
            if white && !previous { flashes.append(frame.time.seconds) }
            previous = white
        }
        // The strobe itself is capped at its source (2.13 Hz here), so the limiter need not step in;
        // the red section below checks that it does when a flash is too fast.
        #expect(!flashes.isEmpty)
        for t in flashes { #expect(flashes.filter { t <= $0 && $0 < t + 1 }.count <= 3) }

        let red = TestPattern(device: device, color: SIMD4(1, 0, 0, 1))
        graph.program.effects.strobe = nil
        graph.program.overlays = [try red.overlay(width: 8, height: 4)]
        var redTransitions: [Double] = []
        var lastRed = false
        for index in 181..<300 {
            graph.program.overlays[0].opacity = index.isMultiple(of: 2) ? 1 : 0
            let frame = timeline.frame(index)
            let image = try renderer.render(frame)
            let outputRed = image[0, 0].y < 0.05
            if outputRed != lastRed { redTransitions.append(frame.time.seconds) }
            lastRed = outputRed
        }
        #expect(!redTransitions.isEmpty)
        #expect(graph.completedStatus().flashLimiterActive || redTransitions.count < 60)
        for t in redTransitions { #expect(redTransitions.filter { t <= $0 && $0 < t + 1 }.count <= 3) }

        // A full-screen white flash at 15 Hz (no source-side cap) must still come out at <= 3 flashes/s.
        let white = TestPattern(device: device, color: SIMD4(1, 1, 1, 1))
        graph.program.overlays = [try white.overlay(width: 8, height: 4)]
        var whiteFlashes: [Double] = []
        var wasWhite = false
        var limitedWhite = false
        for index in 301..<480 {
            graph.program.overlays[0].opacity = (index / 2).isMultiple(of: 2) ? 1 : 0
            let frame = timeline.frame(index)
            let isWhite = try renderer.render(frame)[0, 0].x > 0.8
            if isWhite && !wasWhite { whiteFlashes.append(frame.time.seconds) }
            wasWhite = isWhite
            limitedWhite = limitedWhite || graph.completedStatus().flashLimiterActive
        }
        #expect(limitedWhite)
        #expect(!whiteFlashes.isEmpty)
        for t in whiteFlashes { #expect(whiteFlashes.filter { t <= $0 && $0 < t + 1 }.count <= 3) }
    }

    @Test func nonFiniteFrameHoldsThenUsesSafeScene() throws {
        let (a, _, fx) = try patterns()
        let (graph, renderer) = try makeRenderer(RenderLook(a: a, effects: fx))
        let time = OffscreenTimeline()
        let good = try renderer.render(time.frame(0))
        let device = try Self.context.get().device
        let invalid = TestPattern(device: device, color: SIMD4(Float.nan, 0, 0, 1))
        #expect(!(try renderer.renderRaw(invalid, frame: time.frame(0))).isFinite)
        graph.program.a = RenderScene(invalid)
        #expect(try renderer.render(time.frame(1)).rgba == good.rgba)
        #expect(graph.completedStatus().invalidFrameCount == 1)
        let safe = try renderer.render(time.frame(2))
        #expect(safe.isFinite && !safe.isBlack)
        #expect(graph.completedStatus().isUsingSafeScene)
    }

    @Test func deterministicPulseAndFullChainStayWithin1080pBudget() throws {
        let device = try Self.context.get().device
        let timeline = OffscreenTimeline()
        let raw = try OffscreenRenderer(device: device, width: 32, height: 16)
        let pulse = PulseScene()
        for index in [0, 10, 20, 30] {
            let first = try raw.renderRaw(pulse, frame: timeline.frame(index))
            #expect(first.isFinite && !first.isBlack)
            #expect(try raw.renderRaw(pulse, frame: timeline.frame(index)).rgba == first.rgba)
        }
        var effects = GlobalEffects()
        effects.symmetry = 6.6
        effects.tiles = 2
        effects.twist = -0.4
        effects.slice = 0.5
        effects.spin = 0.05
        effects.lens = .flyEye
        effects.lensAmount = 0.4
        effects.trails = 0.75
        effects.feedbackZoom = 0.01
        effects.feedbackRotation = 0.002
        effects.feedbackHue = 0.002
        effects.heat = 0.35
        effects.kickFlash = 0.22
        effects.fringe = 0.2
        effects.paletteMap = 0.6
        effects.hueDrift = 0.06
        effects.saturation = 1.3
        effects.contrast = 1.1
        effects.vignette = 0.3
        effects.strobe = .sixteenth
        effects.blackout = 0.15
        effects.fade = .iris
        let a = RenderScene(pulse)
        let b = RenderScene(PulseScene())
        let (_, renderer) = try makeRenderer(RenderLook(a: a, b: b, mix: .manual(0.5), blend: .screen,
                                                       effects: effects), width: 1920, height: 1080)
        for index in 0..<8 { try renderer.submit(timeline.frame(index)) }
        let times = try (8..<38).map { try renderer.submit(timeline.frame($0)).frame }.sorted()
        let p95 = times[Int(Double(times.count - 1) * 0.95)]
        #expect(p95 < 1.0 / 60, "1080p p95 frame latency: \(p95 * 1000) ms")
        let result = try renderer.render(timeline.frame(38))
        #expect(result.isFinite && !result.isBlack)
    }
}
