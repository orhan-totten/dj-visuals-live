import Foundation
import Metal
import OOCore

public final class GrowthScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "growth", name: "Growth", category: "Generative", params: [
        sceneSlider(.shape, "Feed Rate", 0.44),
        sceneSlider(.complexity, "Reagent Decay", 0.53),
        sceneSlider(.speed, "Growth Rate", 0.54),
        sceneSlider(.density, "Spore Count", 0.56),
        sceneSlider(.edge, "Relief", 0.66),
        sceneSlider(.contrast, "Logo Mask", 1),
    ])

    public var quality: Float = 1
    private let surfaces: [MTLTexture]
    private let seed: W4bComputePipeline
    private let step: W4bComputePipeline
    private let display: W4bRenderPipeline
    private var state = W4bSceneState()
    private var current = 0
    private var ready = false
    private var logo: MTLTexture?
    private var stepRemainder: Float = 0
    private var injection: Float = 0
    private var injectionSeed: UInt32 = 0

    public init(device: MTLDevice, library: MTLLibrary) throws {
        surfaces = try (0..<2).map { i in
            try w4bTexture("Growth state \(i)", device: device, format: .rg16Float, width: 320, height: 180)
        }
        seed = try W4bComputePipeline(device: device, library: library, name: "w4b_growth_seed")
        step = try W4bComputePipeline(device: device, library: library, name: "w4b_growth_step")
        display = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_growth_view")
    }

    public func resize(to: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        state.update(context, descriptor: Self.descriptor)
        logo = context.assets["logo"].flatMap { $0.textureType == .type2D ? $0 : nil }
        if state.onsetHit > 0 {
            injection = max(injection, state.onsetHit)
            injectionSeed &+= 1
        }
    }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.setResolution(width: target.width, height: target.height)
        frame.motion.w = sceneUnit(quality, fallback: 1)
        let substeps = (1.8 + 3.4 * frame.knobs.z) * (0.50 + 0.50 * frame.motion.w)
        stepRemainder += frame.motion.z * 60 * substeps
        let count = max(injection > 0 ? 1 : 0, min(12, Int(stepRemainder)))
        stepRemainder = max(0, stepRemainder - Float(count))
        if count > 0 || !ready {
            guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
            compute.label = "Growth reaction-diffusion"
            let width = surfaces[0].width, height = surfaces[0].height
            if !ready {
                compute.setTexture(surfaces[current], index: 0)
                seed.dispatch(compute, width: width, height: height)
                compute.memoryBarrier(scope: .textures)
                ready = true
            }
            frame.detail.z = injection
            compute.setBytes(&injectionSeed, length: MemoryLayout<UInt32>.stride, index: 1)
            for _ in 0..<count {
                compute.setBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
                compute.setTexture(surfaces[current], index: 0)
                compute.setTexture(surfaces[1 - current], index: 1)
                step.dispatch(compute, width: width, height: height)
                compute.memoryBarrier(scope: .textures)
                current = 1 - current
                frame.detail.z = 0
            }
            compute.endEncoding()
            injection = 0
        }

        var hasLogo: UInt32 = logo == nil ? 0 : 1
        let surface = surfaces[current]
        display.encode(into: commandBuffer, target: target) { encoder in
            encoder.setFragmentBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setFragmentBytes(&hasLogo, length: MemoryLayout<UInt32>.stride, index: 1)
            encoder.setFragmentTexture(surface, index: 0)
            encoder.setFragmentTexture(logo ?? surface, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}

extension W4bShaders {
    static let growth = #"""
    kernel void w4b_growth_seed(texture2d<half, access::write> surface [[texture(0)]],
                                uint2 id [[thread_position_in_grid]]) {
        float2 uv = w4b_grid_uv(id, surface.get_width(), surface.get_height());
        float2 scaled = uv * float2(9, 6);
        uint2 tile = uint2(floor(scaled));
        uint key = tile.x + 59u * tile.y;
        float2 jitter = float2(w4b_rand(key + 607u), w4b_rand(key + 209u)) * 0.48f;
        float blob = 1 - smoothstep(0.10f, 0.17f, length(fract(scaled) - 0.26f - jitter));
        float seed = blob * step(0.21f, w4b_rand(key));
        surface.write(half4(half(1 - 0.59f * seed), half(0.27f * seed), 0, 0), id);
    }

    float2 w4b_growth_read(texture2d<half, access::read> surface, int2 id, int2 size) {
        return float2(surface.read(w4b_wrap_cell(id, size)).rg);
    }

    kernel void w4b_growth_step(constant W4bFrame& f [[buffer(0)]], constant uint& seed [[buffer(1)]],
                                texture2d<half, access::read> surface [[texture(0)]],
                                texture2d<half, access::write> next [[texture(1)]],
                                uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(surface.get_width(), surface.get_height());
        int2 p = int2(id);
        float2 q = float2(surface.read(id).rg);
        float2 laplacian = 0.2f * (w4b_growth_read(surface, p + int2(1, 0), size) +
                                   w4b_growth_read(surface, p + int2(-1, 0), size) +
                                   w4b_growth_read(surface, p + int2(0, 1), size) +
                                   w4b_growth_read(surface, p + int2(0, -1), size))
                         + 0.05f * (w4b_growth_read(surface, p + int2(1, 1), size) +
                                    w4b_growth_read(surface, p + int2(1, -1), size) +
                                    w4b_growth_read(surface, p + int2(-1, 1), size) +
                                    w4b_growth_read(surface, p + int2(-1, -1), size)) - q;
        float feed = mix(0.023f, 0.050f, f.knobs.x);
        float kill = mix(0.051f, 0.069f, f.knobs.y);
        float reaction = q.x * q.y * q.y;
        float2 rate = float2(-reaction + feed * (1 - q.x), reaction - (feed + kill) * q.y);
        q = saturate(q + laplacian * float2(0.91f, 0.44f) + rate);
        if (f.detail.z > 0) {
            float2 uv = w4b_grid_uv(id, size.x, size.y);
            int spores = 1 + int(round(5 * f.knobs.w));
            float deposit = 0;
            for (int i = 0; i < spores; ++i) {
                uint key = seed * 31u + uint(i) * 59u;
                float2 origin = 0.12f + 0.76f * float2(w4b_rand(key), w4b_rand(key + 713u));
                float2 d = (uv - origin) * float2(1.7778f, 1);
                deposit = max(deposit, exp(-1200 * dot(d, d)) * f.detail.z);
            }
            q = mix(q, float2(0.39f, 0.58f), deposit);
        }
        next.write(half4(half2(q), 0, 0), id);
    }

    fragment float4 w4b_growth_view(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]],
                                     constant uint& hasLogo [[buffer(1)]],
                                     texture2d<half> surface [[texture(0)]],
                                     texture2d<float> logo [[texture(1)]]) {
        float2 uv = in.uv;
        float concentration = float(surface.sample(w4b_repeat, uv).g);
        float relief = float(surface.sample(w4b_repeat, uv + float2(0.004f, -0.005f)).g) - concentration;
        float tissue = smoothstep(0.025f, 0.42f, concentration);
        float border = exp(-14 * abs(concentration - 0.18f)) * tissue;
        float3 color = w4b_palette(f, 0.17f + 0.73f * tissue)
                     * (0.18f + 0.66f * tissue + clamp(relief * 8 * f.trim.z, -0.36f, 0.45f));
        color += f.p4.rgb * border * border * (0.18f + 0.35f * f.trim.z);
        float aperture = 1;
        if (hasLogo != 0) {
            float ratio = float(logo.get_width()) / float(logo.get_height());
            float2 scaling = float2(max(1.0f, f.resolution.z / ratio),
                                    max(1.0f, ratio / f.resolution.z)) * 1.14f;
            float2 mark = (uv - 0.5f) * scaling + 0.5f;
            float alpha = all(mark >= 0) && all(mark <= 1) ? logo.sample(w4b_linear, mark).a : 0;
            aperture = mix(1.0f, alpha, f.trim.w);
        }
        return w4b_output(f.p0.rgb + color * aperture);
    }
    """#
}
