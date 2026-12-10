import Foundation
import Metal
import OOCore

/// Frame bindings supplied by the compositor after resolving a look's asset IDs.
public enum AssetSceneInput {
    public static let mode: ParamID = "mode"
    public static let source: AssetID = "source"
    public static let inputImage: AssetID = "inputImage"
    public static let deckA: AssetID = "deckA"
    public static let deckB: AssetID = "deckB"
    public static let spectrum: AssetID = "spectrum"
    public static let previousFrame: AssetID = "prevFrame"

    /// A choice under the slot key can bind an asset ID directly instead of aliasing the texture.
    static func texture(_ slot: AssetID, in context: FrameContext) -> (any MTLTexture)? {
        if case let .choice(id) = context.params[ParamID(rawValue: slot)] {
            return context.assets[id]
        }
        return context.assets[slot]
    }

    /// Wraps in descriptor order for next/previous actions, including older looks with no mode.
    public static func adjacentMode(in descriptor: SceneDescriptor, from mode: String?, forward: Bool)
        -> String?
    {
        guard let first = descriptor.modes.first else { return nil }
        guard let mode, let index = descriptor.modes.firstIndex(of: mode) else { return first }
        let count = descriptor.modes.count
        return descriptor.modes[(index + (forward ? 1 : count - 1)) % count]
    }
}

public enum AssetSceneError: Error {
    case missingFunction(String)
    case allocationFailed
    case invalidMesh
    case incompatibleDevice
}

/// Compile once during scene preparation and share the library across asset scenes on this device.
public enum AssetSceneLibrary {
    public static func make(device: any MTLDevice) throws -> any MTLLibrary {
        let source = [assetCommonMSL, mediaSceneMSL, mediaFilterMSL, canvasFXMixMSL,
                      objectSceneMSL, shaderInterfaceMSL, shaderSceneMSL].joined(separator: "\n")
        return try device.makeLibrary(source: source, options: nil)
    }

    static func resolve(_ library: any MTLLibrary, device: any MTLDevice, function: String)
        throws -> any MTLLibrary
    {
        if library.device === device, library.functionNames.contains(function) { return library }
        return try make(device: device)
    }
}

func assetFunction(_ library: any MTLLibrary, _ name: String) throws -> any MTLFunction {
    guard let function = library.makeFunction(name: name) else {
        throw AssetSceneError.missingFunction(name)
    }
    return function
}

func sceneParam(_ id: ParamID, _ name: String, _ value: Float, max: Float = 1) -> Param {
    Param(id: id, name: name, default: value, min: 0, max: max)
}

func finiteUnit(_ value: Float) -> Float {
    value.isFinite ? min(1, max(0, value)) : 0
}

extension FrameContext {
    func assetScalar(_ param: Param) -> Float {
        switch params[param.id] {
        case let .scalar(value) where value.isFinite: param.clamped(value)
        case let .toggle(value): value ? param.max : param.min
        default: param.default
        }
    }

    func assetMode(in descriptor: SceneDescriptor) -> UInt32 {
        guard case let .choice(mode) = params[AssetSceneInput.mode],
              let index = descriptor.modes.firstIndex(of: mode) else { return 0 }
        return UInt32(index)
    }
}

struct AssetSceneClock {
    private var origin: SignalTime?

    mutating func elapsed(at time: SignalTime) -> Float {
        if let origin, time < origin { self.origin = nil }
        if origin == nil { origin = time }
        return Float(Double(time.nanoseconds - (origin ?? time).nanoseconds) / 1e9)
    }

    static func kick(in context: FrameContext) -> Float {
        hit(.kick, band: context.signals.audio?.value.kick ?? 0, in: context)
            * context.assetScalar(sceneParam(.react, "React", 1))
    }

    static func hit(_ kind: SignalEvent.Kind, band: Float, in context: FrameContext) -> Float {
        var strength = finiteUnit(band)
        if let onset = context.signals.event, onset.value.kind == kind, onset.timestamp <= context.time {
            let age = Float(Double(context.time.nanoseconds - onset.timestamp.nanoseconds) / 1e9)
            strength = max(strength, finiteUnit(onset.value.strength) * exp(-age * 20))
        }
        return strength
    }
}

struct AssetPalette {
    private var first = SIMD4<Float>(0.06, 0.13, 0.28, 1)
    private var second = SIMD4<Float>(0.16, 0.39, 0.68, 1)
    private var third = SIMD4<Float>(0.29, 0.77, 0.67, 1)
    private var fourth = SIMD4<Float>(0.95, 0.46, 0.31, 1)
    private var fifth = SIMD4<Float>(1, 0.83, 0.48, 1)

    init(_ colors: [PaletteColor] = []) {
        for (index, color) in colors.prefix(5).enumerated() {
            let value = SIMD4(finiteUnit(color.red), finiteUnit(color.green), finiteUnit(color.blue), 1)
            switch index {
            case 0: first = value
            case 1: second = value
            case 2: third = value
            case 3: fourth = value
            default: fifth = value
            }
        }
    }
}

let assetTargetFormats: [MTLPixelFormat] = [.bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba16Float]

struct AssetPass {
    static func pipelines(device: any MTLDevice, library: any MTLLibrary,
                          vertex: String = "ooAssetFullscreen", fragment: String,
                          formats: [MTLPixelFormat] = assetTargetFormats,
                          depth: MTLPixelFormat = .invalid, fragmentLibrary: (any MTLLibrary)? = nil,
                          premultipliedBlend: Bool = false) throws -> [MTLPixelFormat: any MTLRenderPipelineState]
    {
        let vertexFunction = try assetFunction(library, vertex)
        let fragmentFunction = try assetFunction(fragmentLibrary ?? library, fragment)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.depthAttachmentPixelFormat = depth
        var pipelines: [MTLPixelFormat: any MTLRenderPipelineState] = [:]
        if premultipliedBlend {
            let colour = descriptor.colorAttachments[0]!
            colour.isBlendingEnabled = true
            colour.sourceRGBBlendFactor = .one
            colour.sourceAlphaBlendFactor = .one
            colour.destinationRGBBlendFactor = .oneMinusSourceAlpha
            colour.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        for format in formats {
            descriptor.colorAttachments[0].pixelFormat = format
            pipelines[format] = try device.makeRenderPipelineState(descriptor: descriptor)
        }
        return pipelines
    }

    static func encoder(_ command: any MTLCommandBuffer, target: any MTLTexture,
                        pipeline: any MTLRenderPipelineState, slice: Int = 0,
                        depth: (any MTLTexture)? = nil, clear: Bool = false) -> (any MTLRenderCommandEncoder)?
    {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].slice = slice
        pass.colorAttachments[0].loadAction = clear ? .clear : .dontCare
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if let depth {
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        return encoder
    }

    static func placeholder(device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                width: 1, height: 1, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw AssetSceneError.allocationFailed
        }
        var pixel = SIMD4<UInt8>(0, 0, 0, 255)
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
        return texture
    }
}

let assetCommonMSL = """
#include <metal_stdlib>
using namespace metal;

constant float ooPi = 3.14159265359;
constexpr sampler ooSampler(coord::normalized, address::clamp_to_edge, filter::linear);

struct OOAssetRaster {
    float4 position [[position]];
    float2 uv;
};

OOAssetRaster ooAssetTriangle(uint id) {
    float2 corner = float2((id << 1) & 2, id & 2);
    return { float4(corner.x * 2 - 1, 1 - corner.y * 2, 0, 1), corner };
}

vertex OOAssetRaster ooAssetFullscreen(uint id [[vertex_id]]) { return ooAssetTriangle(id); }

float ooLuma(float3 rgb) { return dot(rgb, float3(0.2126, 0.7152, 0.0722)); }
float ooHash(float2 q) { return fract(sin(dot(q, float2(127.1, 311.7))) * 43758.5453); }
float2 ooRotate(float2 q, float a) {
    float s = sin(a), c = cos(a);
    return float2(c * q.x - s * q.y, s * q.x + c * q.y);
}
float ooNoise(float2 q) {
    float2 i = floor(q), f = fract(q);
    f = f * f * (3 - 2 * f);
    return mix(mix(ooHash(i), ooHash(i + float2(1, 0)), f.x),
               mix(ooHash(i + float2(0, 1)), ooHash(i + 1), f.x), f.y);
}
float3 ooRamp(constant float4 *palette, float x) {
    float index = clamp(x, 0.0, 1.0) * 4;
    uint low = min(uint(index), 3u);
    return mix(palette[low].rgb, palette[low + 1].rgb, index - low);
}
float4 ooField(float2 uv, float t, float kick, constant float4 *palette, float phase = 0) {
    float2 q = uv - 0.5;
    float waves = 0.5 + 0.25 * sin(length(q * float2(1.4, 1)) * 24 - t + phase + kick * 3)
                      + 0.23 * sin(uv.x * 7 + uv.y * 5 + t * 0.7 + phase);
    return float4(ooRamp(palette, 0.08 + 0.85 * waves), 1);
}
"""
