import CoreGraphics
import Foundation
import ImageIO
import Metal
import OOCore
import Testing
import UniformTypeIdentifiers
@testable import OORender

/// Renders every catalog scene through the production frame graph with the FX chain on and a kick,
/// the same path the app uses. Set ONONE_SNAPSHOT_DIR to also write PNGs for a visual check.
@Suite struct ProductionGraphSnapshotTests {
    @Test func everySceneDrawsVisiblyThroughTheFrameGraph() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let pipelines = try RenderPipelines(device: device)
        let factory = SceneFactory(device: device)
        let queue = try #require(device.makeCommandQueue())
        let width = 640, height = 360
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderFormat.programPixelFormat, width: width, height: height, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead, .shaderWrite]
        description.storageMode = .shared
        let target = try #require(device.makeTexture(descriptor: description))
        let palette = [0x10131F, 0x263960, 0x4670AC, 0x8DBCEE, 0xEDF3FC].map {
            PaletteColor(red: Float(($0 >> 16) & 255) / 255, green: Float(($0 >> 8) & 255) / 255, blue: Float($0 & 255) / 255)
        }
        var effects = GlobalEffects()
        effects.trails = 0.3
        effects.heat = 0.3
        effects.symmetry = 0
        let outputDir = ProcessInfo.processInfo.environment["ONONE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        let blankAllowed: Set<String> = [BlackScene.descriptor.id, StrobeScene.descriptor.id]

        for descriptor in SceneCatalog.descriptors {
            let scene = try factory.make(sceneID: descriptor.id)
            let graph = try MetalFrameGraph(pipelines: pipelines,
                                            program: RenderLook(a: RenderScene(scene), palette: palette, effects: effects))
            graph.resize(to: CGSize(width: width, height: height), scale: 1)
            var audio = AudioFeatures()
            audio.rms = 0.6; audio.kick = 1; audio.sub = 0.8; audio.bass = 0.7; audio.hatsAir = 0.4
            var tempo = TempoState()
            tempo.bpm = 124; tempo.source = .link
            // Run a second of frames so feedback, trails and simulations settle.
            for frame in 0..<60 {
                let time = SignalTime(nanoseconds: 1_000_000_000 + UInt64(frame) * 16_666_667)
                tempo.beat = Double(frame) / 60 * 124 / 60
                audio.kick = frame % 29 < 3 ? 1 : 0.1
                let signals = SignalSnapshot(audio: SignalSample(audio, at: time), tempo: SignalSample(tempo, at: time))
                let context = FrameContext(signals: signals, params: [:], time: time, beat: tempo.beat,
                                           palette: palette, assets: [:])
                let command = try #require(queue.makeCommandBuffer())
                graph.encode(context: context, into: command, target: target)
                command.commit()
                command.waitUntilCompleted()
                #expect(command.status == .completed, "\(descriptor.id) frame \(frame)")
            }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            let mean = Double(bytes.reduce(0) { $0 + Int($1) }) / Double(bytes.count)
            if !blankAllowed.contains(descriptor.id) {
                #expect(mean > 4, "\(descriptor.id) looks black (mean \(mean))")
            }
            if let outputDir { try writePNG(bytes, width: width, height: height, to: outputDir.appending(path: "\(descriptor.id).png")) }
        }
    }

    private func writePNG(_ bgra: [UInt8], width: Int, height: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = bgra
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let image = try #require(data.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.makeImage()
        })
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
