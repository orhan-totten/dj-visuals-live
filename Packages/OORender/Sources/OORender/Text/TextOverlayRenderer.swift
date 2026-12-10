import Foundation
import Metal

/// Draws letter quads from a text atlas into a see-through, premultiplied overlay texture.
/// Use from one render queue.
public final class TextOverlayRenderer {
    private struct TextGlyphGPU {
        var center: SIMD2<Float>
        var halfSize: SIMD2<Float>
        var atlas: SIMD4<Float>
        var colour: SIMD4<Float>
        var angle: Float
        var padding = SIMD3<Float>(0, 0, 0)
    }

    public static let maximumGlyphs = 4096
    private static let ringSize = 6

    private let pipeline: any MTLRenderPipelineState
    private var ring: [any MTLBuffer] = []
    private var next = 0

    public init(device: any MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
        guard let url = Bundle.module.url(forResource: "Text", withExtension: "metal", subdirectory: "Shaders") else {
            throw RenderError.missingShader("Text")
        }
        let library = try device.makeLibrary(source: try String(contentsOf: url, encoding: .utf8), options: nil)
        guard let vertex = library.makeFunction(name: "oo_textVertex"),
              let fragment = library.makeFunction(name: "oo_textFragment") else { throw RenderError.missingShader("oo_text") }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Text overlay"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let colour = descriptor.colorAttachments[0]!
        colour.pixelFormat = pixelFormat
        colour.isBlendingEnabled = true
        colour.sourceRGBBlendFactor = .one
        colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
        colour.sourceAlphaBlendFactor = .one
        colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let bytes = Self.maximumGlyphs * MemoryLayout<TextGlyphGPU>.stride
        for _ in 0..<Self.ringSize {
            guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else {
                throw RenderError.texture("Text glyph buffer")
            }
            ring.append(buffer)
        }
    }

    /// Clears `target` and draws the glyphs. Groups that share an atlas are drawn in order.
    /// Each command buffer may call this a few times per frame; the buffer ring outlives them.
    public func encode(_ groups: [(atlas: any MTLTexture, glyphs: [TextGlyphInstance])],
                       into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        encoder.label = "Text"
        encoder.setRenderPipelineState(pipeline)
        var aspect = Float(target.width) / Float(max(1, target.height))
        encoder.setVertexBytes(&aspect, length: MemoryLayout<Float>.size, index: 1)
        let buffer = ring[next]
        next = (next + 1) % ring.count
        let storage = buffer.contents().bindMemory(to: TextGlyphGPU.self, capacity: Self.maximumGlyphs)
        var written = 0
        for group in groups {
            let count = min(group.glyphs.count, Self.maximumGlyphs - written)
            guard count > 0 else { continue }
            for i in 0..<count {
                let g = group.glyphs[i]
                storage[written + i] = TextGlyphGPU(center: g.center, halfSize: g.halfSize, atlas: g.atlas,
                                                    colour: g.colour, angle: g.angle)
            }
            encoder.setVertexBuffer(buffer, offset: written * MemoryLayout<TextGlyphGPU>.stride, index: 0)
            encoder.setFragmentTexture(group.atlas, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            written += count
        }
    }
}
