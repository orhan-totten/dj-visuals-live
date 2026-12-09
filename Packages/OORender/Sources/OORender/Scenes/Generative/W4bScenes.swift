import Foundation
import Metal
import OOCore

/// Scene-local cost control. Set this on the render thread before encoding.
public protocol W4bQualityAdjustable: VisualScene {
    /// Normalized work budget. Zero retains the effect at its cheapest setting.
    var quality: Float { get set }
}

public enum W4bScenes {
    public static var types: [any W4bQualityAdjustable.Type] {
        [
            SmokeScene.self, BulbScene.self, LatticeScene.self, KaleidScene.self, FlowScene.self,
            FlockScene.self, GrowthScene.self, DiveScene.self, GeometryScene.self, RigScene.self, ConstellationScene.self,
            MetersScene.self, SolidScene.self, StrobeScene.self, BlackScene.self,
        ]
    }

    /// Build once per device off the render thread, then share the library across scene instances.
    public static func makeLibrary(device: MTLDevice) throws -> MTLLibrary {
        try device.makeLibrary(source: W4bShaders.source, options: nil)
    }
}

enum W4bSceneError: Error {
    case missingFunction(String)
    case allocation(String)
}

enum W4bShaders {
    static var source: String { [shared, utility, procedural, constellation, flow, flock, growth].joined(separator: "\n") }
}

func sceneSlider(_ id: ParamID, _ name: String, _ value: Float = 0.5) -> Param {
    Param(id: id, name: name, default: value, min: 0, max: 1, smoothing: 0.08)
}

func sceneUnit(_ value: Float, fallback: Float = 0) -> Float {
    value.isFinite ? min(1, max(0, value)) : fallback
}

extension FrameContext {
    func sceneScalar(_ id: ParamID, default value: Float) -> Float {
        guard case let .scalar(scalar) = params[id] else { return value }
        return sceneUnit(scalar, fallback: value)
    }
}

// Each field is 16-byte aligned and mirrors W4bFrame in Metal.
struct W4bFrame {
    var knobs = SIMD4<Float>()     // shape, complexity, speed, density
    var trim = SIMD4<Float>()      // fill, tilt, edge, contrast
    var motion = SIMD4<Float>()    // speed-adjusted time, elapsed, dt, quality
    var audio = SIMD4<Float>()     // reacted kick, sub, bass, mid
    var detail = SIMD4<Float>()    // high, build, onset, random walk
    var tempo = SIMD4<Float>()     // bpm, beat phase, absolute beat, phrase pattern
    var resolution = SIMD4<Float>(1, 1, 1, 1) // width, height, aspect, inverse height
    var p0 = SIMD4<Float>(0.009, 0.013, 0.035, 1)
    var p1 = SIMD4<Float>(0.12, 0.11, 0.55, 1)
    var p2 = SIMD4<Float>(0.85, 0.17, 0.36, 1)
    var p3 = SIMD4<Float>(0.26, 0.78, 0.91, 1)
    var p4 = SIMD4<Float>(0.99, 0.93, 0.80, 1)

    mutating func setResolution(width: Int, height: Int) {
        resolution = SIMD4(Float(width), Float(height), Float(width) / Float(height), 1 / Float(height))
    }
}

struct W4bSceneState {
    private(set) var frame = W4bFrame()
    private(set) var beat = 0.0
    private(set) var kickHit: Float = 0
    private(set) var onsetHit: Float = 0
    private var previousTime: SignalTime?
    private var lastEvent: SignalTime?
    private var previousKick: Float = 0
    private var elapsed = 0.0
    private var animation = 0.0
    private var kickEnvelope: Float = 0
    private var onsetEnvelope: Float = 0
    private var randomWalk: Float = 0
    private var seed: UInt32 = 0xC812_A0C1
    private var phraseOffset = 0

    mutating func update(_ context: FrameContext, descriptor: SceneDescriptor, react: Bool = true) {
        for param in descriptor.params {
            let value = context.sceneScalar(param.id, default: param.default)
            switch param.id {
            case .shape: frame.knobs.x = value
            case .complexity: frame.knobs.y = value
            case .speed: frame.knobs.z = value
            case .density: frame.knobs.w = value
            case .fill: frame.trim.x = value
            case .tilt: frame.trim.y = value
            case .edge: frame.trim.z = value
            case .contrast: frame.trim.w = value
            default: break
            }
        }

        let dt: Float
        if let previousTime {
            dt = Float(min(0.05, max(0, context.time.seconds - previousTime.seconds)))
        } else {
            dt = 1 / 60
        }
        previousTime = context.time
        elapsed += Double(dt)
        animation += Double(dt * (0.08 + 1.84 * frame.knobs.z))

        let audio = context.signals.audio?.value ?? AudioFeatures()
        let tempo = context.signals.tempo?.value
        let rawKick = sceneUnit(audio.kick)
        let isKickRising = rawKick >= 0.48 && previousKick < 0.48
        previousKick = rawKick
        kickHit = 0
        onsetHit = 0
        if let event = context.signals.event,
           lastEvent.map({ $0 < event.timestamp }) ?? true {
            lastEvent = event.timestamp
            let strength = sceneUnit(event.value.strength)
            let eventAge = context.time.seconds - event.timestamp.seconds
            if eventAge <= 0.18 {
                switch event.value.kind {
                case .kick: kickHit = strength
                case .snare, .hat: onsetHit = strength
                case .phraseStart: phraseOffset = (phraseOffset + 1) % 12
                default: break
                }
            }
        }
        if isKickRising { kickHit = max(kickHit, rawKick) }
        onsetHit = max(onsetHit, kickHit)
        let reaction = react ? context.sceneScalar(.react, default: 1) : 1
        kickHit *= reaction
        onsetHit *= reaction
        if kickHit > 0 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let step = Float(seed >> 8) / 16_777_215 * 2 - 1
            randomWalk = min(1, max(-1, randomWalk + step * 0.6 * kickHit))
        }
        kickEnvelope = max(kickHit, kickEnvelope * exp(-dt * 8))
        onsetEnvelope = max(onsetHit, onsetEnvelope * exp(-dt * 10))

        let suppliedBPM = tempo?.bpm ?? 0
        let hasClock = suppliedBPM.isFinite && suppliedBPM > 0
        let bpm = hasClock ? min(400, max(20, suppliedBPM)) : 120
        if abs(context.beat) < 1e12, context.beat != 0 {
            beat = context.beat
        } else if hasClock, let suppliedBeat = tempo?.beat, abs(suppliedBeat) < 1e12 {
            beat = suppliedBeat
        } else {
            beat = max(0, elapsed - 1 / 60) * bpm / 60
        }
        let phase = beat - floor(beat)
        let phrase = hasClock ? ((tempo?.phrase ?? 1) % 12 - 1) : phraseOffset
        frame.motion = SIMD4(Float(animation.truncatingRemainder(dividingBy: 4096)),
                             Float(elapsed.truncatingRemainder(dividingBy: 4096)), dt, 1)
        frame.audio = SIMD4(max(kickEnvelope, rawKick * reaction * 0.55),
                            sceneUnit(audio.sub), sceneUnit(audio.bass), sceneUnit(audio.lowMid))
        frame.detail = SIMD4(max(sceneUnit(audio.presence), sceneUnit(audio.hatsAir)),
                             sceneUnit(audio.build), onsetEnvelope, randomWalk)
        frame.tempo = SIMD4(Float(bpm), Float(phase),
                            Float(beat.truncatingRemainder(dividingBy: 3072)),
                            Float((phrase + 12) % 12))
        let defaults = W4bFrame()
        frame.p0 = color(context.palette, 0, defaults.p0)
        frame.p1 = color(context.palette, 1, defaults.p1)
        frame.p2 = color(context.palette, 2, defaults.p2)
        frame.p3 = color(context.palette, 3, defaults.p3)
        frame.p4 = color(context.palette, 4, defaults.p4)
    }

    private func color(_ colors: [PaletteColor], _ index: Int, _ fallback: SIMD4<Float>) -> SIMD4<Float> {
        guard colors.indices.contains(index) else { return fallback }
        let color = colors[index]
        return SIMD4(sceneUnit(color.red, fallback: fallback.x),
                     sceneUnit(color.green, fallback: fallback.y),
                     sceneUnit(color.blue, fallback: fallback.z), 1)
    }
}

struct W4bRenderPipeline {
    private static let formats: [MTLPixelFormat] = [.bgra8Unorm, .bgra8Unorm_srgb, .rgba16Float]
    private let states: [MTLPixelFormat: MTLRenderPipelineState]

    init(device: MTLDevice, library: MTLLibrary, vertex: String = "w4b_fullscreen",
         fragment: String, additive: Bool = false) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try w4bFunction(vertex, in: library)
        descriptor.fragmentFunction = try w4bFunction(fragment, in: library)
        descriptor.label = fragment
        let attachment = descriptor.colorAttachments[0]!
        if additive {
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceColor
            attachment.sourceAlphaBlendFactor = .zero
            attachment.destinationAlphaBlendFactor = .one
        }
        var states: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for format in Self.formats {
            attachment.pixelFormat = format
            states[format] = try device.makeRenderPipelineState(descriptor: descriptor)
        }
        self.states = states
    }

    func encode(into commands: MTLCommandBuffer, target: MTLTexture, load: MTLLoadAction = .dontCare,
                _ draw: (MTLRenderCommandEncoder) -> Void) {
        guard let state = states[target.pixelFormat] else { return }
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = load
        attachment.clearColor = MTLClearColorMake(0, 0, 0, 1)
        attachment.storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = state.label
        encoder.setRenderPipelineState(state)
        draw(encoder)
        encoder.endEncoding()
    }

    func fullscreen(into commands: MTLCommandBuffer, target: MTLTexture, frame: W4bFrame) {
        encode(into: commands, target: target) { encoder in
            var frame = frame
            frame.setResolution(width: target.width, height: target.height)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<W4bFrame>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}

func w4bFunction(_ name: String, in library: MTLLibrary) throws -> MTLFunction {
    guard let function = library.makeFunction(name: name) else { throw W4bSceneError.missingFunction(name) }
    return function
}

func w4bTexture(_ name: String, device: MTLDevice, format: MTLPixelFormat, width: Int, height: Int,
                usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) throws -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: height, mipmapped: false
    )
    descriptor.storageMode = .private
    descriptor.usage = usage
    guard let texture = device.makeTexture(descriptor: descriptor) else { throw W4bSceneError.allocation(name) }
    texture.label = name
    return texture
}

extension W4bShaders {
    static let shared = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct W4bFrame {
        float4 knobs, trim, motion, audio, detail, tempo, resolution;
        float4 p0, p1, p2, p3, p4;
    };
    struct W4bVertex {
        float4 position [[position]];
        float2 uv;
    };

    constant float w4b_pi = 3.141592653589793f;
    constant float w4b_tau = 6.283185307179586f;
    constexpr sampler w4b_linear(filter::linear, address::clamp_to_edge);
    constexpr sampler w4b_repeat(filter::linear, address::repeat);

    vertex W4bVertex w4b_fullscreen(uint id [[vertex_id]]) {
        float2 uv = float2((id << 1) & 2u, id & 2u);
        return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
    }

    float2 w4b_plane(float2 uv, constant W4bFrame& f) {
        return (2.0f * uv - 1.0f) * float2(f.resolution.z, 1);
    }

    float3 w4b_palette(constant W4bFrame& f, float t) {
        t = saturate(t) * 4.0f;
        if (t < 1) return mix(f.p0.rgb, f.p1.rgb, t);
        if (t < 2) return mix(f.p1.rgb, f.p2.rgb, t - 1);
        if (t < 3) return mix(f.p2.rgb, f.p3.rgb, t - 2);
        return mix(f.p3.rgb, f.p4.rgb, t - 3);
    }

    float2 w4b_rotate(float2 p, float a) {
        float c = cos(a), s = sin(a);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    uint w4b_hash(uint x) {
        x ^= x >> 16; x *= 0x7feb352du;
        x ^= x >> 15; x *= 0x846ca68bu;
        return x ^ (x >> 16);
    }

    float w4b_rand(uint x) { return float(w4b_hash(x) >> 8) / 16777216.0f; }

    float w4b_line(float distance, float width, float aa) {
        return 1.0f - smoothstep(width, width + aa, abs(distance));
    }

    float4 w4b_output(float3 color) { return float4(saturate(color), 1); }
    """#
}

struct W4bComputePipeline {
    private let state: MTLComputePipelineState

    init(device: MTLDevice, library: MTLLibrary, name: String) throws {
        state = try device.makeComputePipelineState(function: w4bFunction(name, in: library))
    }

    func dispatch(_ encoder: MTLComputeCommandEncoder, width: Int, height: Int = 1) {
        let lanes = state.threadExecutionWidth
        let rows = min(height, min(8, state.maxTotalThreadsPerThreadgroup / lanes))
        encoder.setComputePipelineState(state)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: lanes, height: rows, depth: 1))
    }
}

func w4bBuffer(_ name: String, device: MTLDevice, length: Int) throws -> MTLBuffer {
    guard let buffer = device.makeBuffer(length: length, options: .storageModePrivate) else {
        throw W4bSceneError.allocation(name)
    }
    buffer.label = name
    return buffer
}
