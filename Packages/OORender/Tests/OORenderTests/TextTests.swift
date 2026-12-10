import Foundation
import Metal
import OOCore
@testable import OORender
import Testing
import simd

struct TextRasterTests {
    @Test func rasterHasOneBoxPerVisibleLetterInReadingOrder() {
        let raster = TextRaster.make(line: "ON ONE", style: TextStyle(fontName: "Helvetica-Bold"), fontPixels: 64)
        #expect(raster.glyphs.count == 5)
        #expect(raster.glyphs.map(\.index) == Array(0..<5))
        #expect(zip(raster.glyphs, raster.glyphs.dropFirst()).allSatisfy { $0.x < $1.x })
        for glyph in raster.glyphs {
            #expect(glyph.x >= 0 && glyph.y >= 0)
            #expect(glyph.x + glyph.width <= Float(raster.width) && glyph.y + glyph.height <= Float(raster.height))
        }
        // Ink inside the first letter's box, none in the corner.
        let first = raster.glyphs[0]
        var ink = 0
        for y in Int(first.y)..<Int(first.y + first.height) {
            for x in Int(first.x)..<Int(first.x + first.width) where raster.pixels[y * raster.width + x] > 128 { ink += 1 }
        }
        #expect(ink > 50)
        #expect(raster.pixels[0] == 0)
    }

    @Test func outlineDrawsLessInkThanFill() {
        func ink(_ outline: Bool) -> Int {
            TextRaster.make(line: "W", style: TextStyle(fontName: "Helvetica-Bold", outline: outline), fontPixels: 96)
                .pixels.filter { $0 > 128 }.count
        }
        #expect(Double(ink(true)) < Double(ink(false)) * 0.75)
        #expect(ink(true) > 0)
    }

    @Test func unknownFontFallsBackAndLongLinesStayInsideTheTextureLimit() {
        let fallback = TextRaster.make(line: "Hi", style: TextStyle(fontName: "No Such Font 123"), fontPixels: 48)
        #expect(fallback.glyphs.count == 2)
        let long = TextRaster.make(line: String(repeating: "WIDE ", count: 40), style: TextStyle())
        #expect(long.width <= TextRaster.maximumWidth)
        #expect(long.line.count <= TextRaster.maximumCharacters)
        #expect(TextRaster.make(line: "", style: TextStyle()).glyphs.isEmpty)
    }

    @Test func fontListIncludesSystemFamiliesAndFaces() {
        let families = TextFonts.families()
        #expect(families.contains("Helvetica"))
        #expect(TextFonts.faces(in: "Helvetica").contains { $0.postScriptName == "Helvetica-Bold" })
        #expect(TextFonts.family(of: "Helvetica-Bold") == "Helvetica")
    }
}

struct TextAnimatorTests {
    private let raster = TextRaster.make(line: "DJ NAME", style: TextStyle(), fontPixels: 64)

    private func layout(_ motion: TextMotion, entrance: TextEntrance = .cut, colouring: TextColouring = .white,
                        palette: [SIMD3<Float>] = [], placement: TextPlacement = TextPlacement(),
                        _ moment: TextMoment = TextMoment(age: 5, beat: 0)) -> [TextGlyphInstance] {
        TextAnimator.instances(glyphs: raster.glyphs, rasterWidth: raster.width, rasterHeight: raster.height,
                               motion: motion, entrance: entrance, colouring: colouring, palette: palette,
                               placement: placement, moment: moment)
    }

    @Test func steadyLineIsCentredAndFitsTheFrame() {
        let glyphs = layout(.steady)
        #expect(glyphs.count == raster.glyphs.count)
        let left = glyphs.map { $0.center.x - $0.halfSize.x }.min()!
        let right = glyphs.map { $0.center.x + $0.halfSize.x }.max()!
        #expect(abs((left + right) / 2 - 0.5) < 0.03)
        let huge = layout(.steady, placement: TextPlacement(size: 0.9))
        let width = huge.map { $0.center.x + $0.halfSize.x }.max()! - huge.map { $0.center.x - $0.halfSize.x }.min()!
        #expect(width <= TextAnimator.maximumWidth + 0.02)
    }

    @Test func spellAddsALetterPerKickAndNeverStallsInSilence() {
        #expect(layout(.spell, TextMoment(age: 0.1, beat: 0, kicks: 0)).count == 1)
        #expect(layout(.spell, TextMoment(age: 0.1, beat: 0, kicks: 3)).count == 4)
        #expect(layout(.spell, TextMoment(age: 60, beat: 0, kicks: 0)).count == raster.glyphs.count)
    }

    @Test func entrancesStartHiddenOrSmallAndSettle() {
        let fade = layout(.steady, entrance: .fade, TextMoment(age: 0, beat: 0))
        #expect(fade.isEmpty || fade.allSatisfy { $0.colour.w < 0.01 })
        #expect(layout(.steady, entrance: .fade, TextMoment(age: 2, beat: 0)).allSatisfy { $0.colour.w > 0.99 })
        let small = layout(.steady, entrance: .spring, TextMoment(age: 0, beat: 0))[0].halfSize.y
        let settled = layout(.steady, entrance: .spring, TextMoment(age: 3, beat: 0))[0].halfSize.y
        #expect(small < settled * 0.7)
    }

    @Test func musicSwellsTheLineAndJoltMovesLettersOnKicks() {
        let quiet = layout(.steady, TextMoment(age: 5, beat: 0, level: 0))[0].halfSize.y
        let loud = layout(.steady, TextMoment(age: 5, beat: 0, level: 1))[0].halfSize.y
        #expect(loud > quiet * 1.1)
        let rest = layout(.jolt, TextMoment(age: 5, beat: 0, kicks: 4, kickPulse: 0))
        let hit = layout(.jolt, TextMoment(age: 5, beat: 0, kicks: 4, kickPulse: 1))
        #expect(zip(rest, hit).contains { simd_distance($0.center, $1.center) > 0.005 })
    }

    @Test func stackAndShadowAddCopiesAndColoursFollowThePalette() {
        #expect(layout(.stack).count == raster.glyphs.count * 5)
        #expect(layout(.steady, placement: TextPlacement(shadow: true)).count == raster.glyphs.count * 2)
        let palette: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        let letters = layout(.steady, colouring: .letters, palette: palette)
        #expect(SIMD3(letters[0].colour.x, letters[0].colour.y, letters[0].colour.z) == palette[0])
        #expect(SIMD3(letters[1].colour.x, letters[1].colour.y, letters[1].colour.z) == palette[1])
        let solid = layout(.steady, colouring: .palette, palette: palette)
        #expect(SIMD3(solid[0].colour.x, solid[0].colour.y, solid[0].colour.z) == palette[1])
        #expect(layout(.steady, colouring: .letters).allSatisfy { $0.colour == SIMD4(1, 1, 1, 1) })
    }

    @Test func everyMotionStaysFiniteOnBadInput() {
        for motion in TextMotion.allCases {
            let glyphs = layout(motion, placement: TextPlacement(size: .nan, spacing: .infinity, aspect: 0),
                                TextMoment(age: .nan, beat: .infinity, kicks: 3, kickPulse: .nan, level: 9))
            #expect(glyphs.allSatisfy { $0.center.x.isFinite && $0.center.y.isFinite && $0.halfSize.x.isFinite
                && $0.angle.isFinite && $0.colour.w.isFinite })
        }
    }
}

@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil ||
                            ProcessInfo.processInfo.environment["ONONE_REQUIRE_METAL"] == "1",
                            "This suite needs a Metal device"))
struct TextOverlayRenderTests {
    @Test func textDrawsThroughTheFrameGraphAndCleanOutputDropsIt() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pipelines = try RenderPipelines(device: device, outputPixelFormat: .rgba16Float)
        let width = 320, height = 180
        let background = TestPattern(device: device, color: SIMD4(0.1, 0.1, 0.1, 1))
        var effects = GlobalEffects()
        effects.autoExposure = false
        let graph = try MetalFrameGraph(pipelines: pipelines, program: RenderLook(a: RenderScene(background),
                                                                                effects: effects))
        graph.flashLimitMode = .off
        let renderer = try OffscreenRenderer(device: device, width: width, height: height, graph: graph)

        let raster = TextRaster.make(line: "HI", style: TextStyle(), fontPixels: 96)
        let atlas = try #require(raster.texture(device: device))
        let glyphs = TextAnimator.instances(glyphs: raster.glyphs, rasterWidth: raster.width,
                                            rasterHeight: raster.height, motion: .steady, entrance: .cut,
                                            colouring: .white, palette: [],
                                            placement: TextPlacement(size: 0.5, aspect: Float(width) / Float(height)),
                                            moment: TextMoment(age: 5, beat: 0))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let overlay = try #require(device.makeTexture(descriptor: descriptor))
        let text = try TextOverlayRenderer(device: device)
        let command = try #require(renderer.queue.makeCommandBuffer())
        text.encode([(atlas, glyphs)], into: command, target: overlay)
        command.commit()
        command.waitUntilCompleted()

        graph.program.overlays = [RenderOverlay(texture: overlay, premultiplied: true)]
        let time = OffscreenTimeline()
        let frame = try renderer.render(time.frame(0))
        #expect(frame.isFinite)
        var bright = 0
        for y in 0..<height { for x in 0..<width where frame[x, y].x > 0.8 { bright += 1 } }
        #expect(bright > width * height / 50, "Expected white letters, found \(bright) bright pixels")
        // The corners stay the background.
        #expect(abs(frame[2, 2].x - 0.1) < 0.02)

        graph.assignment = .clean
        let clean = try renderer.render(time.frame(1))
        var cleanBright = 0
        for y in 0..<height { for x in 0..<width where clean[x, y].x > 0.8 { cleanBright += 1 } }
        #expect(cleanBright == 0)
    }
}
