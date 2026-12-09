import Foundation
import Metal
import OOCore

public final class FlowScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "flow", name: "Flow", category: "Generative", params: [
        sceneSlider(.shape, "Nozzle Spread", 0.62),
        sceneSlider(.complexity, "Vorticity", 0.66),
        sceneSlider(.speed, "Current Speed", 0.58),
        sceneSlider(.density, "Particle Count", 1),
        sceneSlider(.fill, "Dye Retention", 0.60),
        sceneSlider(.edge, "Grain Level", 0.52),
    ])
    private static let capacity = 262_144
    private static let width = 160
    private static let height = 96

    public var quality: Float = 1
    private let field: MTLTexture
    private let advected: MTLTexture
    private let derivatives: MTLTexture
    private let pressure: [MTLTexture]
    private let particles: MTLBuffer
    private let initialize: W4bComputePipeline
    private let seedParticles: W4bComputePipeline
    private let advect: W4bComputePipeline
    private let divergence: W4bComputePipeline
    private let solve: W4bComputePipeline
    private let project: W4bComputePipeline
    private let moveParticles: W4bComputePipeline
    private let background: W4bRenderPipeline
    private let points: W4bRenderPipeline
    private var state = W4bSceneState()
    private var ready = false
    private var pressureIndex = 0

    public init(device: MTLDevice, library: MTLLibrary) throws {
        func grid(_ label: String, _ format: MTLPixelFormat) throws -> MTLTexture {
            try w4bTexture(label, device: device, format: format, width: Self.width, height: Self.height)
        }
        func kernel(_ name: String) throws -> W4bComputePipeline {
            try W4bComputePipeline(device: device, library: library, name: "w4b_flow_\(name)")
        }
        field = try grid("Flow projected velocity and dye", .rgba16Float)
        advected = try grid("Flow advected velocity and dye", .rgba16Float)
        derivatives = try grid("Flow divergence and curl", .rg16Float)
        pressure = try [grid("Flow pressure A", .r16Float), grid("Flow pressure B", .r16Float)]
        particles = try w4bBuffer("Flow particles", device: device,
                                  length: Self.capacity * MemoryLayout<SIMD4<Float>>.stride)
        initialize = try kernel("initialize")
        seedParticles = try kernel("seed_particles")
        advect = try kernel("advect")
        divergence = try kernel("divergence")
        solve = try kernel("solve")
        project = try kernel("project")
        moveParticles = try kernel("move_particles")
        background = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_flow_dye")
        points = try W4bRenderPipeline(device: device, library: library, vertex: "w4b_flow_points",
                                       fragment: "w4b_flow_grain", additive: true)
    }

    public func resize(to: CGSize, scale: Float) {}
    public func update(context: FrameContext) { state.update(context, descriptor: Self.descriptor) }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.motion.w = sceneUnit(quality, fallback: 1)
        frame.setResolution(width: target.width, height: target.height)
        let count = 8192 + Int(Float(Self.capacity - 8192) * frame.knobs.w * frame.motion.w)
        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        compute.label = "Flow fluid and tracer simulation"
        compute.setBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
        compute.setBuffer(particles, offset: 0, index: 1)
        compute.setTexture(field, index: 0)
        compute.setTexture(derivatives, index: 1)
        compute.setTexture(pressure[pressureIndex], index: 2)
        if !ready {
            initialize.dispatch(compute, width: Self.width, height: Self.height)
            seedParticles.dispatch(compute, width: Self.capacity)
            compute.memoryBarrier(scope: [.buffers, .textures])
            ready = true
        }

        compute.setTexture(advected, index: 2)
        advect.dispatch(compute, width: Self.width, height: Self.height)
        compute.memoryBarrier(scope: .textures)

        compute.setTexture(advected, index: 0)
        divergence.dispatch(compute, width: Self.width, height: Self.height)
        compute.memoryBarrier(scope: .textures)

        let iterations = 6 + Int(10 * frame.motion.w)
        for _ in 0..<iterations {
            compute.setTexture(pressure[pressureIndex], index: 2)
            compute.setTexture(pressure[1 - pressureIndex], index: 3)
            solve.dispatch(compute, width: Self.width, height: Self.height)
            compute.memoryBarrier(scope: .textures)
            pressureIndex = 1 - pressureIndex
        }
        compute.setTexture(pressure[pressureIndex], index: 2)
        compute.setTexture(field, index: 3)
        project.dispatch(compute, width: Self.width, height: Self.height)
        compute.memoryBarrier(scope: .textures)

        compute.setTexture(field, index: 0)
        moveParticles.dispatch(compute, width: count)
        compute.endEncoding()

        background.encode(into: commandBuffer, target: target) { encoder in
            encoder.setFragmentBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setFragmentTexture(field, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        points.encode(into: commandBuffer, target: target, load: .load) { encoder in
            encoder.setVertexBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setVertexBuffer(particles, offset: 0, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        }
    }
}

extension W4bShaders {
    static let flow = #"""
    struct W4bParticleVertex {
        float4 position [[position]];
        float size [[point_size]];
        float2 direction;
        float3 light;
    };

    float2 w4b_grid_uv(uint2 id, uint width, uint height) {
        return (float2(id) + 0.5f) / float2(width, height);
    }

    uint2 w4b_wrap_cell(int2 cell, int2 size) {
        return uint2((cell + size) % size);
    }

    float4 w4b_flow_seed(uint id) {
        return float4(w4b_rand(id * 7u + 11u), w4b_rand(id * 7u + 37u), w4b_rand(id * 7u + 173u), 0);
    }

    kernel void w4b_flow_initialize(texture2d<half, access::write> field [[texture(0)]],
                                    texture2d<half, access::write> derivatives [[texture(1)]],
                                    texture2d<half, access::write> pressure [[texture(2)]],
                                    uint2 id [[thread_position_in_grid]]) {
        float2 uv = w4b_grid_uv(id, field.get_width(), field.get_height());
        float2 p = uv - 0.5f;
        float spiral = exp(-14 * dot(p, p));
        float2 velocity = 0.22f * spiral * float2(-p.y, p.x);
        float pigment = exp(-80 * dot(p - float2(-0.16f, 0.05f), p - float2(-0.16f, 0.05f)));
        field.write(half4(half2(velocity), half(0.25f * pigment), half(0.15f * spiral)), id);
        derivatives.write(half4(0), id);
        pressure.write(half4(0), id);
    }

    kernel void w4b_flow_seed_particles(device float4* particles [[buffer(1)]],
                                        uint id [[thread_position_in_grid]]) {
        particles[id] = w4b_flow_seed(id);
    }

    kernel void w4b_flow_advect(constant W4bFrame& f [[buffer(0)]],
                                texture2d<half> field [[texture(0)]],
                                texture2d<half, access::read> derivatives [[texture(1)]],
                                texture2d<half, access::write> result [[texture(2)]],
                                uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(field.get_width(), field.get_height());
        float2 uv = w4b_grid_uv(id, size.x, size.y);
        float dt = f.motion.z * (0.5f + f.knobs.z);
        float2 current = float2(field.sample(w4b_repeat, uv).xy);
        float4 value = float4(field.sample(w4b_repeat, uv - dt * current));
        int2 cell = int2(id);
        float left = abs(float(derivatives.read(w4b_wrap_cell(cell + int2(-1, 0), size)).y));
        float right = abs(float(derivatives.read(w4b_wrap_cell(cell + int2(1, 0), size)).y));
        float top = abs(float(derivatives.read(w4b_wrap_cell(cell + int2(0, -1), size)).y));
        float bottom = abs(float(derivatives.read(w4b_wrap_cell(cell + int2(0, 1), size)).y));
        float2 gradient = float2(right - left, bottom - top);
        float2 normal = gradient / max(0.001f, length(gradient));
        float vortex = clamp(float(derivatives.read(id).y), -7.0f, 7.0f);
        float2 force = float2(normal.y, -normal.x) * vortex * (0.01f + 0.035f * f.knobs.y);
        float injection = 0, pigment = 0;
        for (int nozzle = 0; nozzle < 3; ++nozzle) {
            float angle = float(nozzle) * w4b_tau / 3 + f.motion.x * 0.54f;
            float2 center = float2(0.5f) + float2(cos(angle), sin(angle)) * (0.12f + 0.24f * f.knobs.x);
            float2 offset = uv - center;
            float influence = exp(-dot(offset, offset) * (93.0f - 48.0f * f.knobs.x) / (1 + f.audio.x));
            float strength = 0.18f + 0.9f * f.audio.x + 0.56f * f.audio.z;
            force += influence * (float2(-offset.y, offset.x) * (2.4f + 3.8f * f.knobs.y)
                   + offset * 1.8f * f.audio.x) * strength;
            injection += influence * (0.28f + 2.2f * f.audio.x + 1.05f * f.audio.z);
            pigment += influence * (0.18f + 0.72f * f.detail.x) * (0.7f + float(nozzle) * 0.6f);
        }
        value.xy = clamp(value.xy * exp(-dt * 0.78f) + dt * force, -0.42f, 0.42f);
        value.zw = saturate(value.zw * exp(-dt * (2.3f - f.trim.x * 1.85f))
                            + dt * float2(injection, pigment));
        result.write(half4(value), id);
    }

    kernel void w4b_flow_divergence(texture2d<half, access::read> field [[texture(0)]],
                                    texture2d<half, access::write> derivatives [[texture(1)]],
                                    uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(field.get_width(), field.get_height());
        int2 cell = int2(id);
        float2 dx = 0.5f * float2(field.read(w4b_wrap_cell(cell + int2(1, 0), size)).xy
                                - field.read(w4b_wrap_cell(cell + int2(-1, 0), size)).xy) * float(size.x);
        float2 dy = 0.5f * float2(field.read(w4b_wrap_cell(cell + int2(0, 1), size)).xy
                                - field.read(w4b_wrap_cell(cell + int2(0, -1), size)).xy) * float(size.y);
        derivatives.write(half4(half(dx.x + dy.y), half(dx.y - dy.x), 0, 0), id);
    }

    kernel void w4b_flow_solve(texture2d<half, access::read> derivatives [[texture(1)]],
                               texture2d<half, access::read> pressure [[texture(2)]],
                               texture2d<half, access::write> output [[texture(3)]],
                               uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(pressure.get_width(), pressure.get_height());
        int2 cell = int2(id);
        float2 weight = float2(size) * float2(size);
        float x = float(pressure.read(w4b_wrap_cell(cell + int2(1, 0), size)).x)
                + float(pressure.read(w4b_wrap_cell(cell + int2(-1, 0), size)).x);
        float y = float(pressure.read(w4b_wrap_cell(cell + int2(0, 1), size)).x)
                + float(pressure.read(w4b_wrap_cell(cell + int2(0, -1), size)).x);
        float p = (dot(float2(x, y), weight) - float(derivatives.read(id).x)) / (2 * (weight.x + weight.y));
        output.write(half4(half(clamp(p, -0.04f, 0.04f))), id);
    }

    kernel void w4b_flow_project(texture2d<half, access::read> advected [[texture(0)]],
                                 texture2d<half, access::read> pressure [[texture(2)]],
                                 texture2d<half, access::write> field [[texture(3)]],
                                 uint2 id [[thread_position_in_grid]]) {
        int2 size = int2(field.get_width(), field.get_height());
        int2 cell = int2(id);
        float x = float(pressure.read(w4b_wrap_cell(cell + int2(1, 0), size)).x)
                - float(pressure.read(w4b_wrap_cell(cell + int2(-1, 0), size)).x);
        float y = float(pressure.read(w4b_wrap_cell(cell + int2(0, 1), size)).x)
                - float(pressure.read(w4b_wrap_cell(cell + int2(0, -1), size)).x);
        float4 value = float4(advected.read(id));
        value.xy = clamp(value.xy - 0.5f * float2(x, y) * float2(size), -0.46f, 0.46f);
        field.write(half4(value), id);
    }

    kernel void w4b_flow_move_particles(constant W4bFrame& f [[buffer(0)]],
                                        device float4* particles [[buffer(1)]],
                                        texture2d<half> field [[texture(0)]],
                                        uint id [[thread_position_in_grid]]) {
        float4 p = particles[id];
        float4 fluid = float4(field.sample(w4b_repeat, p.xy));
        float angle = w4b_tau * p.z;
        float2 drift = float2(cos(angle), sin(angle)) * (0.008f + 0.028f * (1 - fluid.z));
        p.xy = fract(p.xy + (fluid.xy + drift) * f.motion.z * (0.40f + 1.22f * f.knobs.z));
        p.w = fluid.z;
        particles[id] = p;
    }

    fragment float4 w4b_flow_dye(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]],
                                  texture2d<half> field [[texture(0)]]) {
        float4 fluid = float4(field.sample(w4b_repeat, in.uv));
        float density = saturate(fluid.z * 1.34f);
        float film = powr(density, 0.62f);
        float highlight = exp(-26 * abs(density - 0.35f)) * saturate(1.2f * fluid.w);
        float3 pigment = w4b_palette(f, 0.22f + 0.45f * fluid.w + 0.23f * density);
        return w4b_output(f.p0.rgb + pigment * film * 0.78f + f.p4.rgb * highlight * 0.17f);
    }

    vertex W4bParticleVertex w4b_flow_points(uint id [[vertex_id]], constant W4bFrame& f [[buffer(0)]],
                                             device const float4* particles [[buffer(1)]]) {
        float4 p = particles[id];
        float3 pigment = w4b_palette(f, 0.36f + 0.58f * p.z);
        float size = (1.4f + 1.2f * f.trim.z + 0.65f * p.w) * clamp(f.resolution.y / 1080, 0.6f, 1.8f);
        float intensity = (0.015f + 0.24f * p.w) * (0.2f + 0.8f * f.trim.z);
        return { float4(p.xy * float2(2, -2) + float2(-1, 1), 0, 1), size, float2(0), pigment * intensity };
    }

    fragment float4 w4b_flow_grain(W4bParticleVertex in [[stage_in]], float2 point [[point_coord]]) {
        float2 p = point * 2 - 1;
        return float4(in.light * saturate(1 - dot(p, p)), 1);
    }
    """#
}
