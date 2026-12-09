import Foundation
import Metal
import OOCore

public final class ConstellationScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(
        id: "constellation", name: "Constellation", category: "Generative", params: [
            sceneSlider(.shape, "Field Radius", 0.60),
            sceneSlider(.speed, "Drift", 0.38),
            sceneSlider(.density, "Growth Rate", 0.65),
            sceneSlider(.edge, "Link Weight", 0.46),
            sceneSlider(.contrast, "Star Intensity", 0.53),
        ]
    )
    private struct Node {
        var star = SIMD4<Float>()               // position, birth time, spectral color
        var link = SIMD4<Float>(-1, 0, 0, 0)    // parent index, generation, parent's generation, kick
    }

    public var quality: Float = 1
    private static let capacity = 120
    private let background: W4bRenderPipeline
    private let links: W4bRenderPipeline
    private let stars: W4bRenderPipeline
    private var state = W4bSceneState()
    private var nodes = Array(repeating: Node(), count: capacity)
    private var count = 0
    private var cursor = 0
    private var generation: UInt32 = 0
    private var time: Float = 0
    private var births: Float = 0

    public init(device: MTLDevice, library: MTLLibrary) throws {
        background = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_starfield")
        links = try W4bRenderPipeline(device: device, library: library, vertex: "w4b_star_link",
                                      fragment: "w4b_star_ink", additive: true)
        stars = try W4bRenderPipeline(device: device, library: library, vertex: "w4b_star_node",
                                      fragment: "w4b_star_glow", additive: true)
    }

    public func resize(to: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        state.update(context, descriptor: Self.descriptor)
        let f = state.frame
        time = f.motion.y
        let limit = 24 + Int(96 * sceneUnit(quality, fallback: 1))
        count = min(count, limit)
        cursor %= limit

        if count == 0 {
            for _ in 0..<20 { grow(frame: f, kick: 0, limit: limit) }
        }
        births += f.motion.z * (0.8 + f.knobs.w * (4 * f.audio.w + 7 * f.detail.x))
        let ambient = Int(births)
        births -= Float(ambient)
        let burst = state.kickHit > 0 ? 2 + Int(7 * f.knobs.w * state.kickHit) : 0
        for i in 0..<(ambient + burst) {
            grow(frame: f, kick: i < burst ? state.kickHit : 0, limit: limit)
        }
    }

    private func grow(frame: W4bFrame, kick: Float, limit: Int) {
        if count < limit { cursor = count }
        generation = (generation + 1) % 8_388_608
        let step = Float(generation)
        let radius = (0.4 + 0.48 * frame.knobs.x)
            * sqrt((0.12 + step * 0.618_034).truncatingRemainder(dividingBy: 1))
        let angle = (step * 2.399_963).truncatingRemainder(dividingBy: 2 * .pi)
        let position = SIMD2(cos(angle), sin(angle)) * radius * (1 + 0.18 * kick)
        let shade = sceneUnit(0.20 + 0.43 * frame.detail.x + 0.23 * frame.audio.w + 0.27 * kick)
        var node = Node(star: SIMD4(position.x, position.y, time, shade),
                        link: SIMD4(-1, step, 0, kick))
        var best: Float = 0.55 * 0.55
        for i in 0..<count where i != cursor {
            let candidate = nodes[i]
            let age = (time - candidate.star.z + 4096).truncatingRemainder(dividingBy: 4096)
            let dx = candidate.star.x - position.x
            let dy = candidate.star.y - position.y
            let distance = dx * dx + dy * dy
            if age < 14, distance < best {
                best = distance
                node.link.x = Float(i)
                node.link.z = candidate.link.y
            }
        }
        nodes[cursor] = node
        count = min(count + 1, limit)
        cursor = (cursor + 1) % limit
    }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.setResolution(width: target.width, height: target.height)
        background.fullscreen(into: commandBuffer, target: target, frame: frame)
        guard count > 0 else { return }
        links.encode(into: commandBuffer, target: target, load: .load) { encoder in
            bindNodes(encoder, frame: frame)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
        }
        stars.encode(into: commandBuffer, target: target, load: .load) { encoder in
            bindNodes(encoder, frame: frame)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        }
    }

    private func bindNodes(_ encoder: MTLRenderCommandEncoder, frame: W4bFrame) {
        var uniform = frame
        var active = UInt32(count)
        encoder.setVertexBytes(&uniform, length: MemoryLayout<W4bFrame>.stride, index: 0)
        encoder.setVertexBytes(&active, length: MemoryLayout<UInt32>.stride, index: 2)
        nodes.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return }
            encoder.setVertexBytes(address, length: count * MemoryLayout<Node>.stride, index: 1)
        }
    }
}

extension W4bShaders {
    static let constellation = #"""
    struct W4bNode { float4 star, link; };
    struct W4bLinkVertex {
        float4 position [[position]];
        float edge;
        float3 light;
    };
    struct W4bStarVertex {
        float4 position [[position]];
        float size [[point_size]];
        float3 light;
    };

    float w4b_node_age(W4bNode node, constant W4bFrame& f) {
        return fmod(f.motion.y - node.star.z + 4096, 4096.0f);
    }

    float2 w4b_star_position(W4bNode node, constant W4bFrame& f) {
        float age = w4b_node_age(node, f);
        float ripple = node.link.w * exp(-5 * age) + f.audio.x * 0.24f;
        float2 p = w4b_rotate(node.star.xy * (1 + 0.25f * ripple), f.motion.x * 0.12f);
        p += 0.032f * sin(f.motion.x * 0.55f + 9 * p.yx + float2(0, 1.5f));
        return p;
    }

    vertex W4bLinkVertex w4b_star_link(uint id [[vertex_id]], uint index [[instance_id]],
                                       constant W4bFrame& f [[buffer(0)]],
                                       constant W4bNode* nodes [[buffer(1)]],
                                       constant uint& count [[buffer(2)]]) {
        W4bNode child = nodes[index];
        int parent = int(child.link.x);
        if (parent < 0 || uint(parent) >= count || nodes[parent].link.y != child.link.z) {
            return { float4(2, 2, 0, 1), 0, float3(0) };
        }
        float age = max(w4b_node_age(child, f), w4b_node_age(nodes[parent], f));
        float2 a = w4b_star_position(child, f);
        float2 b = w4b_star_position(nodes[parent], f);
        float2 delta = b - a;
        float2 normal = float2(-delta.y, delta.x) / max(length(delta), 0.00001f);
        bool end = id == 2 || id == 4 || id == 5;
        // Triangles use (-a,+a,-b) and (+a,+b,-b).
        float side = (id == 0 || id == 2 || id == 5) ? -1.0f : 1.0f;
        float2 p = (end ? b : a) + side * normal * (1.8f + 3 * f.trim.z) * f.resolution.w;
        p.x /= max(1.0f, f.resolution.z);
        p.y *= min(1.0f, f.resolution.z);
        float3 pigment = w4b_palette(f, 0.30f + 0.48f * child.star.w);
        return { float4(p, 0, 1), side, pigment * exp(-0.10f * age) * (0.19f + 0.26f * f.trim.z) };
    }

    fragment float4 w4b_star_ink(W4bLinkVertex in [[stage_in]]) {
        return float4(in.light * (1 - smoothstep(0.02f, 1.0f, abs(in.edge))), 1);
    }

    vertex W4bStarVertex w4b_star_node(uint id [[vertex_id]], constant W4bFrame& f [[buffer(0)]],
                                       constant W4bNode* nodes [[buffer(1)]]) {
        W4bNode node = nodes[id];
        float age = w4b_node_age(node, f);
        float2 p = w4b_star_position(node, f);
        p *= float2(1 / max(1.0f, f.resolution.z), min(1.0f, f.resolution.z));
        float intensity = 0.18f + (0.36f + 0.35f * f.trim.w) * exp(-0.10f * age);
        float size = min(24.0f, max(2.5f, f.resolution.y * (0.0055f + 0.007f * node.link.w * exp(-3 * age))));
        return { float4(p, 0, 1), size, w4b_palette(f, 0.41f + 0.57f * node.star.w) * intensity };
    }

    fragment float4 w4b_star_glow(W4bStarVertex in [[stage_in]], float2 point [[point_coord]]) {
        float2 p = point * 2 - 1;
        float r2 = dot(p, p);
        float axes = exp(-22 * min(abs(p.x), abs(p.y))) * exp(-3 * r2);
        return float4(in.light * ((0.8f * exp(-7 * r2) + 0.24f * axes)
                      * (1 - smoothstep(0.66f, 1.0f, r2))), 1);
    }

    fragment float4 w4b_starfield(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float2 cell = in.uv * float2(87, 60);
        uint2 index = uint2(floor(cell));
        float light = w4b_rand(index.x + 113u * index.y);
        float star = step(0.982f, light) * exp(-120 * dot(fract(cell) - 0.5f, fract(cell) - 0.5f));
        return w4b_output(f.p0.rgb * 0.75f + f.p1.rgb * exp(-2.9f * dot(p, p)) * 0.12f
                          + f.p3.rgb * (0.14f * star));
    }
    """#
}
