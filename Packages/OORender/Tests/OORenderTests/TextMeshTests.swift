import CoreText
import Foundation
import Metal
import OOCore
@testable import OORender
import simd
import Testing

private func filledArea(_ text: String, font: String) -> (mesh: Double, outline: Double) {
    let ctFont = CTFontCreateWithName(font as CFString, 100, nil)
    var mesh = 0.0, outline = 0.0
    for character in text {
        var chars = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        CTFontGetGlyphsForCharacters(ctFont, &chars, &glyphs, chars.count)
        guard let path = CTFontCreatePathForGlyph(ctFont, glyphs[0], nil) else { continue }
        let contours = Outline.contours(of: path, tolerance: 0.4)
        for (a, b, c) in Outline.caps(contours) {
            mesh += ((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        }
        // The true filled area under the non-zero rule, by the exact slab method.
        for (a, b, c) in Outline.slabs(contours) {
            outline += ((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
        }
    }
    return (mesh, outline)
}

@Test func slabsMatchEarClippingOnCleanShapesAndHandleOverlaps() {
    let square: [SIMD2<Double>] = [[0, 0], [10, 0], [10, 10], [0, 10]]
    let hole: [SIMD2<Double>] = [[3, 3], [3, 7], [7, 7], [7, 3]]
    func area(_ t: [Outline.Triangle]) -> Double {
        t.map { (($0.1.x - $0.0.x) * ($0.2.y - $0.0.y) - ($0.2.x - $0.0.x) * ($0.1.y - $0.0.y)) / 2 }.reduce(0, +)
    }
    #expect(abs(area(Outline.slabs([square, hole])) - 84) < 1e-9)
    #expect(abs(area(Outline.caps([square, hole])) - 84) < 1e-9)
    // Two overlapping squares wound the same way fill their union once.
    let shifted = square.map { $0 + SIMD2(5, 5) }
    #expect(abs(area(Outline.caps([square, shifted])) - 175) < 1e-9)
}

@Test(arguments: ["Helvetica-Bold", "Times-Roman", "Didot", "AvenirNext-Heavy", "Futura-Medium", "Menlo-Regular"])
func capsCoverExactlyTheLetterShapesIncludingHoles(font: String) {
    // Letters with one hole, two holes, nested shapes and tight curves.
    let (mesh, outline) = filledArea("OBAg8@%&e", font: font)
    #expect(outline > 0)
    #expect(abs(mesh - outline) / outline < 0.002, "\(font): mesh \(mesh) vs outline \(outline)")
}

@Test func lineExtrudesToAClosedSolidThatFramesInItsBox() throws {
    let mesh = try #require(TextMesh.make(line: "ON ONE", fontName: "Helvetica-Bold", thickness: 0.3))
    #expect(mesh.indices.count % 3 == 0)
    #expect(mesh.positions.count == mesh.normals.count)
    #expect(abs(mesh.depth - 30) < 0.01)
    #expect(mesh.width > mesh.height * 3)
    // Closed surface: the walls' normals cancel out and the front and back caps match.
    var sum = SIMD3<Float>.zero
    for i in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = mesh.positions[Int(mesh.indices[i])], b = mesh.positions[Int(mesh.indices[i + 1])]
        let c = mesh.positions[Int(mesh.indices[i + 2])]
        sum += simd_cross(b - a, c - a)
    }
    #expect(simd_length(sum) < 1)
    let half = mesh.normalizedHalfExtents
    #expect(half.x > 0.9 && half.y < 0.3)
    #expect(TextMesh.make(line: "   ", fontName: "Helvetica-Bold") == nil)
}

@Test func threeDTextRendersFacingTheCameraOnASeeThroughBackground() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let text = try #require(TextMesh.make(line: "LIVE", fontName: "Helvetica-Bold", thickness: 0.4))
    let mesh = try ObjectMesh(device: device, positions: text.positions, indices: text.indices, normals: text.normals)
    let scene = try #require(try SceneFactory(device: device).make(sceneID: ObjectScene.descriptor.id) as? ObjectScene)
    scene.transparentBackground = true
    try scene.setMesh(mesh)
    let aspect: Float = 3
    scene.pose = .init(zoom: ObjectScene.fit(halfExtents: text.normalizedHalfExtents, aspect: aspect), kick: 0)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 600, height: 200,
                                                              mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let target = try #require(device.makeTexture(descriptor: descriptor))
    scene.update(context: FrameContext(signals: SignalSnapshot(), params: [:], time: .now, beat: 0,
                                       palette: RenderPalette.resolved([])))
    let queue = try #require(device.makeCommandQueue())
    let buffer = try #require(queue.makeCommandBuffer())
    scene.encode(into: buffer, target: target)
    buffer.commit()
    buffer.waitUntilCompleted()
    var pixels = [UInt8](repeating: 0, count: 600 * 200 * 4)
    target.getBytes(&pixels, bytesPerRow: 600 * 4, from: MTLRegionMake2D(0, 0, 600, 200), mipmapLevel: 0)
    func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * 600 + x) * 4 + 3] }
    var covered = 0, minX = 600, maxX = 0, minY = 200, maxY = 0
    for y in 0..<200 { for x in 0..<600 where alpha(x, y) > 0 {
        covered += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    } }
    // Filled, centred, wider than tall, and nothing touches the edges (so no clipping).
    #expect(covered > 600 * 200 / 10)
    #expect(minX > 2 && maxX < 597 && minY > 2 && maxY < 197)
    #expect(maxX - minX > (maxY - minY) * 2)
    #expect(abs((minX + maxX) / 2 - 300) < 30)
    #expect(alpha(1, 1) == 0)
}


@Test func layersBehindSitUnderTheModelButOverTheBackdrop() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let scene = try #require(try SceneFactory(device: device).make(sceneID: ObjectScene.descriptor.id) as? ObjectScene)
    func texture(_ w: Int, _ h: Int) throws -> any MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return try #require(device.makeTexture(descriptor: d))
    }
    // An opaque pure-red sheet (BGRA) laid behind the built-in model.
    let red = try texture(4, 4)
    let redPixels: [UInt8] = (0..<64).map { $0 % 4 == 2 || $0 % 4 == 3 ? 255 : 0 }
    red.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: redPixels, bytesPerRow: 16)
    scene.layersBehind = [ObjectScene.Layer(texture: red)]
    let target = try texture(256, 256)
    scene.update(context: FrameContext(signals: SignalSnapshot(), params: [:], time: .now, beat: 0,
                                       palette: RenderPalette.resolved([])))
    let queue = try #require(device.makeCommandQueue())
    let buffer = try #require(queue.makeCommandBuffer())
    scene.encode(into: buffer, target: target)
    buffer.commit()
    buffer.waitUntilCompleted()
    var pixels = [UInt8](repeating: 0, count: 256 * 256 * 4)
    target.getBytes(&pixels, bytesPerRow: 256 * 4, from: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0)
    func pixel(_ x: Int, _ y: Int) -> (b: UInt8, g: UInt8, r: UInt8) {
        let i = (y * 256 + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }
    let corner = pixel(2, 2)
    #expect(corner.r == 255 && corner.g == 0 && corner.b == 0)
    // Somewhere the model covers the red sheet.
    var covered = 0
    for y in stride(from: 0, to: 256, by: 4) { for x in stride(from: 0, to: 256, by: 4) {
        let p = pixel(x, y)
        if !(p.r == 255 && p.g == 0 && p.b == 0) { covered += 1 }
    } }
    #expect(covered > 200)
}

@Test func thinnedDustStillCoversTheWholeWord() throws {
    let text = try #require(TextMesh.make(line: "WWWWWWWW", fontName: "Helvetica-Bold"))
    let geometry = try ObjectGeometry(positions: text.positions, indices: text.indices, normals: text.normals,
                                      dustSamples: 20_000)
    #expect(geometry.dust.count == 20_000)
    // The first 5% of points (what a low density draws) reach both ends and every letter.
    let few = geometry.dust.prefix(1_000).map(\.position.x)
    let all = geometry.dust.map(\.position.x)
    let low = all.min()!, high = all.max()!
    #expect(few.min()! < low + (high - low) * 0.05)
    #expect(few.max()! > high - (high - low) * 0.05)
    var buckets = [Int](repeating: 0, count: 8)
    for x in few { buckets[min(7, Int((x - low) / (high - low) * 8))] += 1 }
    #expect(buckets.allSatisfy { $0 > 60 })
}
