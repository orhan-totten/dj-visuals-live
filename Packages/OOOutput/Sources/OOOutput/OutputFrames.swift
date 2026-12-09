import Foundation
import Metal
import OOCore
import os

/// A completed texture. The producer must keep its contents unchanged for this lease.
public final class OutputFrame: @unchecked Sendable {
    public let texture: any MTLTexture
    public let time: SignalTime

    public init(texture: any MTLTexture, time: SignalTime) {
        self.texture = texture
        self.time = time
    }
}

public final class OutputFrames: Sendable {
    private let latest = OSAllocatedUnfairLock<OutputFrame?>(initialState: nil)

    public init() {}
    public func submit(_ frame: OutputFrame) { latest.withLock { $0 = frame } }
    public func current() -> OutputFrame? { latest.withLock { $0 } }
}

/// Each render queue owns its pool. Weak leases prevent overwriting a texture
/// still used by a monitor, Syphon, the recorder or an in-flight GPU command.
public final class OutputTexturePool {
    private final class Slot {
        let texture: any MTLTexture
        weak var lease: OutputFrame?
        init(texture: any MTLTexture) { self.texture = texture }
    }

    private let device: any MTLDevice
    private let capacity: Int
    private var slots: [Slot] = []

    public init(device: any MTLDevice, capacity: Int = 4) {
        self.device = device
        self.capacity = max(1, capacity)
    }

    public func acquire(width: Int, height: Int, at time: SignalTime) -> OutputFrame? {
        guard width > 0, height > 0 else { return nil }
        slots.removeAll { $0.lease == nil && ($0.texture.width != width || $0.texture.height != height) }
        let slot: Slot
        if let available = slots.first(where: { $0.lease == nil }) {
            slot = available
        } else {
            guard slots.count < capacity else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                      height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            slot = Slot(texture: texture)
            slots.append(slot)
        }
        let frame = OutputFrame(texture: slot.texture, time: time)
        slot.lease = frame
        return frame
    }
}

/// Where an overlay sits: centre in 0…1 frame coordinates (y down) and size as a fraction of the frame.
public struct OverlayPlacement: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var size: Float

    public init(x: Float = 0.5, y: Float = 0.5, size: Float = 1.0 / 3.0) {
        self.x = x
        self.y = y
        self.size = size
    }
}

public final class OutputBlitter: Sendable {
    private let pipeline: any MTLRenderPipelineState

    public init(device: any MTLDevice) throws {
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "outputVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "outputFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Test bars and blackout can be encoded without a source texture.
    public func encode(_ source: (any MTLTexture)?, to target: any MTLTexture, in buffer: any MTLCommandBuffer,
                       aspect: OutputAspect, testPattern: Bool = false,
                       gain: Float = 1, invert: Bool = false, whiteMix: Float = 0,
                       blend: (any MTLTexture)? = nil, blendAmount: Float = 0, overlay: Bool = false,
                       placement: OverlayPlacement = OverlayPlacement()) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        guard source != nil || testPattern else { return }
        let sourceAspect = source.map { Float($0.width) / Float($0.height) } ?? 1
        let ratio = sourceAspect / (Float(target.width) / Float(target.height))
        var uvScale = SIMD2<Float>(1, 1)
        switch aspect {
        case .fit: uvScale = SIMD2(max(1, 1 / ratio), max(1, ratio))
        case .fill: uvScale = SIMD2(min(1, 1 / ratio), min(1, ratio))
        case .stretch: break
        }
        var options = SIMD4(gain, invert ? 1 : 0, whiteMix, testPattern ? 1 : 0)
        var mix = SIMD2(blend == nil ? 0 : blendAmount, overlay ? 1 : 0)
        var place = SIMD4(placement.x, placement.y, max(0.02, placement.size), 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentTexture(blend, index: 1)
        encoder.setFragmentBytes(&uvScale, length: MemoryLayout.size(ofValue: uvScale), index: 0)
        encoder.setFragmentBytes(&options, length: MemoryLayout.size(ofValue: options), index: 1)
        encoder.setFragmentBytes(&mix, length: MemoryLayout.size(ofValue: mix), index: 2)
        encoder.setFragmentBytes(&place, length: MemoryLayout.size(ofValue: place), index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex outputVertex(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2, id & 2);
        return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
    }
    fragment float4 outputFragment(Vertex in [[stage_in]], texture2d<float> source [[texture(0)]],
                                   texture2d<float> second [[texture(1)]], constant float2 &scale [[buffer(0)]],
                                   constant float4 &options [[buffer(1)]], constant float2 &blend [[buffer(2)]],
                                   constant float4 &place [[buffer(3)]]) {
        if (options.w > 0) {
            const float3 bars[8] = { float3(.75), float3(.75,.75,0), float3(0,.75,.75), float3(0,.75,0),
                                     float3(.75,0,.75), float3(.75,0,0), float3(0,0,.75), float3(0) };
            float3 color = in.uv.y < .8 ? bars[min(uint(in.uv.x * 8), 7u)] : float3(in.uv.x);
            if (abs(in.uv.x - .5) < .001 || abs(in.uv.y - .5) < .001) color = float3(1);
            return float4(color * options.x, 1);
        }
        float2 uv = (in.uv - .5) * scale + .5;
        if (any(uv < 0) || any(uv > 1)) return float4(0, 0, 0, 1);
        constexpr sampler linear(coord::normalized, filter::linear, address::clamp_to_edge);
        float3 color = source.sample(linear, uv).rgb;
        if (blend.x > 0) {
            if (blend.y > 0) {
                float textureAspect = float(second.get_width()) / float(second.get_height());
                float sourceAspect = float(source.get_width()) / float(source.get_height());
                float relative = textureAspect / sourceAspect;
                float2 logoUV = (uv - place.xy) * float2(max(1., 1. / relative), max(1., relative)) / place.z + .5;
                if (all(logoUV >= 0) && all(logoUV <= 1)) {
                    float4 logo = second.sample(linear, logoUV);
                    color = mix(color, logo.rgb, logo.a * blend.x);
                }
            } else {
                color = mix(color, second.sample(linear, uv).rgb, blend.x);
            }
        }
        if (options.y > 0) color = 1 - color;
        return float4(mix(color, float3(1), options.z) * options.x, 1);
    }
    """
}
