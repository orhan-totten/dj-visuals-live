import Foundation
import Metal
import OOCore

public final class FlockScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "flock", name: "Flock", category: "Generative", params: [
        sceneSlider(.shape, "Cohesion", 0.62),
        sceneSlider(.speed, "Cruising Speed", 0.55),
        sceneSlider(.density, "Agent Count", 1),
        sceneSlider(.tilt, "Turn Bias", 0.60),
        sceneSlider(.edge, "Chrome Highlight", 0.72),
    ])
    private static let capacity = 65_536
    private static let cells = 48 * 30

    public var quality: Float = 1
    private let agents: MTLBuffer
    private let sums: MTLBuffer
    private let averages: MTLBuffer
    private let seed: W4bComputePipeline
    private let reset: W4bComputePipeline
    private let bin: W4bComputePipeline
    private let average: W4bComputePipeline
    private let steer: W4bComputePipeline
    private let background: W4bRenderPipeline
    private let points: W4bRenderPipeline
    private var state = W4bSceneState()
    private var ready = false

    public init(device: MTLDevice, library: MTLLibrary) throws {
        func kernel(_ name: String) throws -> W4bComputePipeline {
            try W4bComputePipeline(device: device, library: library, name: "w4b_flock_\(name)")
        }
        let vector = MemoryLayout<SIMD4<Float>>.stride
        agents = try w4bBuffer("Flock agents", device: device, length: Self.capacity * vector)
        // The Metal sum has five scalar 32-bit atomics. Averages use one float4 per cell.
        sums = try w4bBuffer("Flock cell sums", device: device,
                              length: Self.cells * 5 * MemoryLayout<Int32>.stride)
        averages = try w4bBuffer("Flock cell averages", device: device, length: Self.cells * vector)
        seed = try kernel("seed")
        reset = try kernel("reset")
        bin = try kernel("bin")
        average = try kernel("average")
        steer = try kernel("steer")
        background = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_flock_space")
        points = try W4bRenderPipeline(device: device, library: library, vertex: "w4b_flock_points",
                                       fragment: "w4b_flock_chrome", additive: true)
    }

    public func resize(to: CGSize, scale: Float) {}
    public func update(context: FrameContext) { state.update(context, descriptor: Self.descriptor) }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.motion.w = sceneUnit(quality, fallback: 1)
        frame.setResolution(width: target.width, height: target.height)
        let count = 4096 + Int(Float(Self.capacity - 4096) * frame.knobs.w * frame.motion.w)

        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        compute.label = "Flock neighborhood and steering"
        compute.setBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
        compute.setBuffer(agents, offset: 0, index: 1)
        compute.setBuffer(sums, offset: 0, index: 2)
        compute.setBuffer(averages, offset: 0, index: 3)
        if !ready {
            seed.dispatch(compute, width: Self.capacity)
            ready = true
        }
        reset.dispatch(compute, width: Self.cells)
        compute.memoryBarrier(scope: .buffers)
        bin.dispatch(compute, width: count)
        compute.memoryBarrier(scope: .buffers)
        average.dispatch(compute, width: Self.cells)
        compute.memoryBarrier(scope: .buffers)
        steer.dispatch(compute, width: count)
        compute.endEncoding()

        background.fullscreen(into: commandBuffer, target: target, frame: frame)
        points.encode(into: commandBuffer, target: target, load: .load) { encoder in
            encoder.setVertexBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.setVertexBuffer(agents, offset: 0, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        }
    }
}

extension W4bShaders {
    static let flock = #"""
    constant int2 w4b_flock_size = int2(48, 30);
    constant float w4b_flock_quantum = 16384.0f;

    struct W4bFlockSum {
        atomic_int x, y, vx, vy;
        atomic_uint count;
    };

    kernel void w4b_flock_seed(device float4* agents [[buffer(1)]], uint id [[thread_position_in_grid]]) {
        float spin = w4b_tau * w4b_rand(id + 59u);
        float2 center = float2(0.5f) + 0.16f * float2(cos(spin * 1.8f), sin(spin * 1.8f));
        float radial = 0.32f * sqrt(w4b_rand(id + 127u));
        float2 outward = float2(cos(spin), sin(spin));
        agents[id] = float4(fract(center + radial * outward), 0.09f * float2(-outward.y, outward.x));
    }

    kernel void w4b_flock_reset(device W4bFlockSum* sums [[buffer(2)]], uint id [[thread_position_in_grid]]) {
        atomic_store_explicit(&sums[id].x, 0, memory_order_relaxed);
        atomic_store_explicit(&sums[id].y, 0, memory_order_relaxed);
        atomic_store_explicit(&sums[id].vx, 0, memory_order_relaxed);
        atomic_store_explicit(&sums[id].vy, 0, memory_order_relaxed);
        atomic_store_explicit(&sums[id].count, 0u, memory_order_relaxed);
    }

    uint w4b_flock_index(uint2 cell) { return cell.y * uint(w4b_flock_size.x) + cell.x; }

    kernel void w4b_flock_bin(device const float4* agents [[buffer(1)]], device W4bFlockSum* sums [[buffer(2)]],
                              uint id [[thread_position_in_grid]]) {
        float4 agent = agents[id];
        uint2 cell = min(uint2(agent.xy * float2(w4b_flock_size)), uint2(w4b_flock_size - 1));
        device W4bFlockSum& sum = sums[w4b_flock_index(cell)];
        int4 quantized = int4(agent * w4b_flock_quantum);
        atomic_fetch_add_explicit(&sum.x, quantized.x, memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.y, quantized.y, memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.vx, quantized.z, memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.vy, quantized.w, memory_order_relaxed);
        atomic_fetch_add_explicit(&sum.count, 1u, memory_order_relaxed);
    }

    kernel void w4b_flock_average(device W4bFlockSum* sums [[buffer(2)]], device float4* cells [[buffer(3)]],
                                  uint id [[thread_position_in_grid]]) {
        device W4bFlockSum& sum = sums[id];
        uint count = atomic_load_explicit(&sum.count, memory_order_relaxed);
        if (count == 0) {
            cells[id] = float4(-1, 0, 0, 0);
            return;
        }
        int4 values = int4(atomic_load_explicit(&sum.x, memory_order_relaxed),
                           atomic_load_explicit(&sum.y, memory_order_relaxed),
                           atomic_load_explicit(&sum.vx, memory_order_relaxed),
                           atomic_load_explicit(&sum.vy, memory_order_relaxed));
        cells[id] = float4(values) / (float(count) * w4b_flock_quantum);
    }

    kernel void w4b_flock_steer(constant W4bFrame& f [[buffer(0)]], device float4* agents [[buffer(1)]],
                                device const float4* cells [[buffer(3)]], uint id [[thread_position_in_grid]]) {
        float4 agent = agents[id];
        float2 position = agent.xy, velocity = agent.zw;
        int2 bin = int2(position * float2(w4b_flock_size));
        float2 center = 0, heading = 0, avoid = 0;
        float weight = 0;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                uint2 cell = w4b_wrap_cell(bin + int2(x, y), w4b_flock_size);
                float4 mean = cells[w4b_flock_index(cell)];
                if (mean.x < 0) continue;
                float2 offset = mean.xy - position;
                offset -= round(offset);
                float distance = length(offset);
                float w = exp(-22 * distance);
                center += offset * w;
                heading += mean.zw * w;
                avoid -= offset * saturate((0.024f - distance) * 42) / max(0.007f, distance);
                weight += w;
            }
        }
        float build = f.detail.y;
        float inverse = 1 / max(weight, 1.0f);
        float2 field = position - 0.5f + float2(sin(f.motion.x * 0.28f), cos(f.motion.x * 0.25f)) * 0.14f;
        float turn = (f.trim.y - 0.5f) * 2;
        float2 acceleration = center * inverse * (2 + 9 * f.knobs.x + 15 * build)
                            + (heading * inverse - velocity) * (0.45f + 1.9f * build)
                            + 0.25f * avoid * (1 - 0.55f * build)
                            - field * (0.32f + 0.9f * build) + float2(-field.y, field.x) * (turn * 0.92f);
        float randomAngle = w4b_tau * w4b_rand(id * 13u) + 3.0f * f.detail.w;
        float2 scattering = float2(cos(randomAngle), sin(randomAngle));
        float2 radial = field / max(0.045f, length(field));
        acceleration += (scattering * 1.80f + radial * 1.45f) * f.audio.x;
        velocity += acceleration * f.motion.z;
        float speed = length(velocity);
        float cruise = 0.036f + 0.086f * f.knobs.z + 0.09f * f.audio.x;
        if (speed > 0.00001f) velocity *= clamp(speed, cruise * 0.48f, cruise) / speed;
        else velocity = scattering * cruise * 0.48f;
        agents[id] = float4(fract(position + velocity * f.motion.z), velocity);
    }

    fragment float4 w4b_flock_space(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float light = exp(-1.9f * dot(p - float2(0.32f, -0.32f), p - float2(0.32f, -0.32f)));
        return w4b_output(f.p0.rgb * 0.6f + f.p1.rgb * light * 0.12f);
    }

    vertex W4bParticleVertex w4b_flock_points(uint id [[vertex_id]], constant W4bFrame& f [[buffer(0)]],
                                              device const float4* agents [[buffer(1)]]) {
        float4 agent = agents[id];
        float2 direction = agent.zw * float2(f.resolution.z, 1);
        direction /= max(0.001f, length(direction));
        float reflectance = 0.5f + 0.5f * dot(direction, float2(-0.6f, -0.8f));
        float3 metal = mix(float3(0.57f, 0.72f, 0.82f), w4b_palette(f, 0.69f + reflectance * 0.27f), 0.48f);
        float size = (2.2f + 1.65f * f.trim.z + 0.94f * f.audio.x) * clamp(f.resolution.y / 1080, 0.67f, 1.65f);
        return { float4(agent.xy * float2(2, -2) + float2(-1, 1), 0, 1), size, direction,
                 metal * (0.27f + 0.62f * reflectance) };
    }

    fragment float4 w4b_flock_chrome(W4bParticleVertex in [[stage_in]], float2 point [[point_coord]]) {
        float2 p = 2 * point - 1;
        float along = dot(p, in.direction), across = dot(p, float2(-in.direction.y, in.direction.x));
        float body = 1 - smoothstep(0.64f, 1.0f, abs(along) + 1.65f * abs(across));
        float glint = exp(-26 * abs(across + 0.13f)) * (0.35f + 0.65f * saturate(along + 0.45f));
        return float4(in.light * body * (0.26f + 0.74f * glint), 1);
    }
    """#
}
