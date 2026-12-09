import Foundation
import Metal
import OOCore

/// W5 or its integration adapter resolves IDs to compiled and prepared shader programs.
public protocol ShaderProgramProvider {
    func shaderProgram(for id: AssetID) -> ShaderProgram?
}

/// Description of an ISF input at the index assigned by the translator.
/// Image bindings use fragment textures starting at 3. Other inputs use float4 slots in buffer 1.
public enum ShaderInput: Sendable {
    case float(Param)
    case boolean(Param)
    case event(Param)
    case choice(Param, values: [Int])
    case point(x: Param, y: Param)
    case color(red: Param, green: Param, blue: Param, alpha: Param)
    case image(slot: AssetID)

    public var parameters: [Param] {
        switch self {
        case let .float(param), let .boolean(param), let .event(param), let .choice(param, _): [param]
        case let .point(x, y): [x, y]
        case let .color(red, green, blue, alpha): [red, green, blue, alpha]
        case .image: []
        }
    }

    func value(in context: FrameContext) -> SIMD4<Float> {
        switch self {
        case let .float(param): SIMD4(context.assetScalar(param), 0, 0, 0)
        case let .boolean(param), let .event(param): SIMD4(context.assetScalar(param) == 0 ? 0 : 1, 0, 0, 0)
        case let .choice(param, values):
            Self.choiceValue(context.assetScalar(param), values: values)
        case let .point(x, y): SIMD4(context.assetScalar(x), context.assetScalar(y), 0, 0)
        case let .color(red, green, blue, alpha):
            SIMD4(context.assetScalar(red), context.assetScalar(green),
                  context.assetScalar(blue), context.assetScalar(alpha))
        case .image: .zero
        }
    }

    private static func choiceValue(_ value: Float, values: [Int]) -> SIMD4<Float> {
        guard let first = values.first else { return .zero }
        let number = value.isFinite ? value : Float(first)
        let nearest = values.min { abs(Float($0) - number) < abs(Float($1) - number) } ?? first
        return SIMD4(Float(nearest), 0, 0, 0)
    }
}

/// A single-pass fragment pipeline prepared from the library produced by OOAssets.
/// Construct it on a loading queue so translation and pipeline compilation stay off the render thread.
public final class ShaderProgram: Sendable {
    fileprivate let pipelines: [MTLPixelFormat: any MTLRenderPipelineState]
    fileprivate let valueInputs: [ShaderInput]
    fileprivate let imageSlots: [AssetID]
    fileprivate let device: any MTLDevice

    public let inputs: [ShaderInput]
    public var parameters: [Param] { inputs.flatMap(\.parameters) }

    /// Declarations that the W5 translator can prepend to the generated MSL source.
    public static let metalInterface = shaderInterfaceMSL

    public init(device: any MTLDevice, vertexLibrary: any MTLLibrary, fragmentLibrary: any MTLLibrary,
                fragmentName: String, inputs: [ShaderInput] = []) throws {
        guard vertexLibrary.device === device, fragmentLibrary.device === device else {
            throw AssetSceneError.incompatibleDevice
        }
        self.device = device
        self.inputs = inputs
        valueInputs = inputs.filter { if case .image = $0 { return false }; return true }
        imageSlots = inputs.compactMap { if case let .image(slot) = $0 { return slot }; return nil }
        // Inline setFragmentBytes is limited to 4 KiB. Fragment texture slots 0–2 are reserved for host textures.
        guard valueInputs.count <= 256, imageSlots.count <= 28 else {
            throw ShaderProgramError.tooManyInputs
        }
        let library = try AssetSceneLibrary.resolve(vertexLibrary, device: device, function: "ooShaderVertex")
        pipelines = try AssetPass.pipelines(device: device, library: library, vertex: "ooShaderVertex",
                                          fragment: fragmentName, fragmentLibrary: fragmentLibrary)
    }
}

public enum ShaderProgramError: Error {
    case tooManyInputs
}

public final class ShaderScene: VisualScene {
    private static let speed = sceneParam(.speed, "Speed", 1, max: 4)
    private static let amount = sceneParam(.density, "Kick Zoom", 0.6)
    private static let detail = sceneParam(.complexity, "Detail", 0.65)

    public static let descriptor = SceneDescriptor(
        id: "shader", name: "Shader", category: "Assets", params: [speed, amount, detail],
        modes: ["isf"]
    )

    private let device: any MTLDevice
    private let fallback: ShaderProgram
    private let placeholder: any MTLTexture
    private var program: ShaderProgram?
    private var uniformValues: [SIMD4<Float>] = []
    private var images: [(any MTLTexture)?] = []
    private var image: (any MTLTexture)?
    private var spectrum: (any MTLTexture)?
    private var previous: (any MTLTexture)?
    private var clock = AssetSceneClock()
    private var uniforms = ShaderUniforms()
    private var previousTime: Float?

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        self.device = device
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooShaderFallback")
        fallback = try ShaderProgram(device: device, vertexLibrary: library, fragmentLibrary: library,
                                     fragmentName: "ooShaderFallback")
        placeholder = try AssetPass.placeholder(device: device)
    }

    /// Activate only after preparation succeeds, keeping the previous program on compile failure.
    public func setProgram(_ program: ShaderProgram?) throws {
        if let program, program.device !== device { throw AssetSceneError.incompatibleDevice }
        self.program = program
        uniformValues = Array(repeating: .zero, count: program?.valueInputs.count ?? 0)
        images = Array(repeating: nil, count: program?.imageSlots.count ?? 0)
    }

    /// A missing or unprepared shader keeps the previous working program.
    public func setProgram(id: AssetID, from provider: any ShaderProgramProvider) throws {
        guard let prepared = provider.shaderProgram(for: id) else { return }
        try setProgram(prepared)
    }

    public func resize(to size: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        let now = clock.elapsed(at: context.time)
        let speed = context.assetScalar(Self.speed)
        let delta = max(0, now - (previousTime ?? now))
        uniforms.time += delta * speed
        uniforms.timeDelta = delta * speed
        if previousTime != nil { uniforms.frameIndex &+= 1 }
        previousTime = now
        uniforms.amount = context.assetScalar(Self.amount)
        uniforms.detail = context.assetScalar(Self.detail)
        uniforms.updateSignals(context)
        image = AssetSceneInput.texture(AssetSceneInput.inputImage, in: context)
            ?? AssetSceneInput.texture(AssetSceneInput.source, in: context)
        spectrum = AssetSceneInput.texture(AssetSceneInput.spectrum, in: context)
        previous = AssetSceneInput.texture(AssetSceneInput.previousFrame, in: context)
        if let program {
            for (index, input) in program.valueInputs.enumerated() {
                uniformValues[index] = input.value(in: context)
            }
            for (index, slot) in program.imageSlots.enumerated() {
                images[index] = AssetSceneInput.texture(slot, in: context)
            }
        }
    }

    public func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        guard let pipeline = (program ?? fallback).pipelines[target.pixelFormat],
              let encoder = AssetPass.encoder(commandBuffer, target: target, pipeline: pipeline)
        else { return }
        uniforms.renderSize = SIMD2(Float(target.width), Float(target.height))
        let source = readable(image, target: target)
        uniforms.hasInputImage = source == nil ? 0 : 1

        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if !uniformValues.isEmpty {
            uniformValues.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1)
            }
        }
        encoder.setFragmentTexture(source ?? placeholder, index: 0)
        encoder.setFragmentTexture(readable(spectrum, target: target) ?? placeholder, index: 1)
        encoder.setFragmentTexture(readable(previous, target: target) ?? placeholder, index: 2)
        for (index, texture) in images.enumerated() {
            encoder.setFragmentTexture(readable(texture, target: target) ?? placeholder, index: index + 3)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func readable(_ texture: (any MTLTexture)?, target: any MTLTexture) -> (any MTLTexture)? {
        guard let texture, texture !== target, texture.device === device, texture.textureType == .type2D
        else { return nil }
        return texture
    }
}

struct ShaderUniforms {
    var palette = AssetPalette()
    var renderSize = SIMD2<Float>(1, 1)
    var time: Float = 0
    var timeDelta: Float = 0
    var audioLevel: Float = 0
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var kick: Float = 0
    var snare: Float = 0
    var hat: Float = 0
    var beatPhase: Float = 0
    var barPhase: Float = 0
    var bpm: Float = 0
    var build: Float = 0
    var reaction: Float = 0
    var amount: Float = 0
    var detail: Float = 0
    var frameIndex: UInt32 = 0
    var hasInputImage: UInt32 = 0

    mutating func updateSignals(_ context: FrameContext) {
        let audio = context.signals.audio?.value ?? AudioFeatures()
        let tempo = context.signals.tempo?.value ?? TempoState()
        palette = AssetPalette(context.palette)
        audioLevel = finiteUnit(audio.rms)
        bass = finiteUnit(audio.bass)
        mid = (finiteUnit(audio.lowMid) + finiteUnit(audio.vocal)) * 0.5
        high = (finiteUnit(audio.presence) + finiteUnit(audio.hatsAir)) * 0.5
        kick = AssetSceneClock.hit(.kick, band: audio.kick, in: context)
        snare = AssetSceneClock.hit(.snare, band: audio.snareBody, in: context)
        hat = AssetSceneClock.hit(.hat, band: audio.hatsAir, in: context)
        beatPhase = finiteUnit(Float(tempo.beatPhase))
        barPhase = finiteUnit(Float(tempo.barPhase))
        bpm = tempo.bpm.isFinite ? Float(min(Double(Float.greatestFiniteMagnitude), max(0, tempo.bpm))) : 0
        build = finiteUnit(audio.build)
        reaction = kick * context.assetScalar(sceneParam(.react, "React", 1))
    }
}
