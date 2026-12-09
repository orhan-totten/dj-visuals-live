import Foundation
import Metal
import OOCore
@testable import OORender
import Testing

/// Headless tests can reuse the same render pipeline, timestamp, signals and seed as a live frame.
struct OffscreenFrame {
    let width: Int
    let height: Int
    let rgba: [Float16]
    let frameSeconds: Double
    let gpuSeconds: Double

    var isFinite: Bool { rgba.allSatisfy(\.isFinite) }

    var isBlack: Bool {
        !rgba.indices.contains { $0 % 4 != 3 && rgba[$0] > 0.001 }
    }

    subscript(x: Int, y: Int) -> SIMD4<Float> {
        let offset = (y * width + x) * 4
        return SIMD4(Float(rgba[offset]), Float(rgba[offset + 1]), Float(rgba[offset + 2]), Float(rgba[offset + 3]))
    }

    func expectGold(_ name: String, tolerance: Float = 0.015,
                    sourceLocation: SourceLocation = #_sourceLocation) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "ppm", subdirectory: "Goldens"))
        let tokens = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isWhitespace)
        #expect(tokens.prefix(4) == ["P3", Substring(String(width)), Substring(String(height)), "255"],
                sourceLocation: sourceLocation)
        let rgb = tokens.dropFirst(4).compactMap { Float($0) }
        try #require(rgb.count == width * height * 3)
        var maxDifference: Float = 0
        for (index, expected) in rgb.enumerated() {
            let stored = index + index / 3
            maxDifference = max(maxDifference, abs(Float(rgba[stored]) - expected / 255))
        }
        #expect(isFinite, sourceLocation: sourceLocation)
        #expect(maxDifference <= tolerance, "\(name) peak channel error: \(maxDifference)", sourceLocation: sourceLocation)
    }
}

final class OffscreenRenderer {
    let queue: any MTLCommandQueue
    let target: any MTLTexture
    private let graph: MetalFrameGraph?

    init(device: any MTLDevice, width: Int = 8, height: Int = 4, graph: MetalFrameGraph? = nil) throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        self.target = try #require(device.makeTexture(descriptor: descriptor))
        self.queue = try #require(device.makeCommandQueue())
        self.graph = graph
    }

    @discardableResult
    func submit(_ frame: FrameContext) throws -> (frame: Double, gpu: Double) {
        let graph = try #require(graph)
        return try encode { try graph.encodeFrame(context: frame, into: $0, target: target) }
    }

    func render(_ frame: FrameContext) throws -> OffscreenFrame {
        readback(try submit(frame))
    }

    /// Check the unprocessed scene target too, before presentation clamps colours or falls back.
    func renderRaw(_ scene: any VisualScene, frame: FrameContext) throws -> OffscreenFrame {
        scene.resize(to: CGSize(width: target.width, height: target.height), scale: 1)
        scene.update(context: frame)
        return try readback(encode { scene.encode(into: $0, target: target) })
    }

    private func encode(_ encode: (any MTLCommandBuffer) throws -> Void) throws -> (frame: Double, gpu: Double) {
        let start = SignalTime.now
        let command = try #require(queue.makeCommandBuffer())
        try encode(command)
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed, "\(String(describing: command.error))")
        return (SignalTime.now.seconds - start.seconds, max(0, command.gpuEndTime - command.gpuStartTime))
    }

    private func readback(_ times: (frame: Double, gpu: Double)) -> OffscreenFrame {
        let width = target.width
        let height = target.height
        var rgba = [Float16](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return OffscreenFrame(width: width, height: height, rgba: rgba, frameSeconds: times.frame, gpuSeconds: times.gpu)
    }
}

struct OffscreenTimeline {
    var seed: UInt32 = 42
    var fps: Double = 60
    var bpm: Double = 128

    func frame(_ index: Int) -> FrameContext {
        let seconds = Double(index) / fps
        let time = SignalTime(nanoseconds: UInt64((seconds * 1_000_000_000).rounded()))
        let beat = seconds * bpm / 60
        var tempo = TempoState()
        tempo.source = .tap
        tempo.bpm = bpm
        tempo.beat = beat
        tempo.beatPhase = beat - floor(beat)
        var audio = AudioFeatures()
        audio.kick = Float(exp(-tempo.beatPhase * 16))
        audio.bass = Float((seed &* 1_664_525 &+ UInt32(truncatingIfNeeded: index) &* 1_013_904_223) >> 24) / 255
        audio.isSilent = false
        let bus = SignalBus()
        bus.publish(tempo: SignalSample(tempo, at: time))
        bus.publish(audio: SignalSample(audio, at: time))
        return FrameContext(signals: bus.snapshot(), params: ["render.seed": .scalar(Float(seed & 0xFFFFFF))],
                            time: time, beat: beat)
    }
}

final class TestPattern: VisualScene {
    static let descriptor = SceneDescriptor(id: "tests.pattern", name: "Test Pattern", category: "Tests")
    let device: any MTLDevice
    private let pixel: (Int, Int, Int, Int) -> SIMD4<Float>
    private var texture: (any MTLTexture)?

    init(device: any MTLDevice, _ pixel: @escaping (Int, Int, Int, Int) -> SIMD4<Float>) {
        self.device = device
        self.pixel = pixel
    }

    convenience init(device: any MTLDevice, color: SIMD4<Float>) {
        self.init(device: device) { _, _, _, _ in color }
    }

    convenience init(device: any MTLDevice, library: any MTLLibrary) throws {
        self.init(device: device, color: SIMD4(0.2, 0.3, 0.4, 1))
    }

    func resize(to size: CGSize, scale: Float) {
        let width = Int(size.width)
        let height = Int(size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)
        var rgba: [SIMD4<Float16>] = []
        rgba.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = pixel(x, y, width, height)
                rgba.append(SIMD4(Float16(c.x), Float16(c.y), Float16(c.z), Float16(c.w)))
            }
        }
        rgba.withUnsafeBytes {
            texture?.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                             withBytes: $0.baseAddress!, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
        }
        self.texture = texture
    }

    func overlay(width: Int, height: Int, placement: OverlayPlacement = .clean) throws -> RenderOverlay {
        resize(to: CGSize(width: width, height: height), scale: 1)
        return RenderOverlay(texture: try #require(texture), placement: placement)
    }

    func update(context: FrameContext) {}

    func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        guard let texture, let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, to: target, destinationSlice: 0, destinationLevel: 0,
                  sliceCount: 1, levelCount: 1)
        blit.endEncoding()
    }
}
