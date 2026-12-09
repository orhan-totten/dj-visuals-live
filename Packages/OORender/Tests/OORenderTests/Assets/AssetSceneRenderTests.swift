import Foundation
import Metal
import OOCore
import OORender
import Testing

// Set ONONE_REQUIRE_METAL=1 on hardware validation runners to make a missing GPU fail CI.
private let requiresMetal = ProcessInfo.processInfo.environment["ONONE_REQUIRE_METAL"] == "1"

@Suite(.serialized, .enabled(if: requiresMetal || MTLCreateSystemDefaultDevice() != nil,
                             "Offscreen rendering requires a Metal device"))
struct AssetSceneRenderTests {
    @Test func canvasModes() throws {
        let gpu = try AssetSceneGPU()
        try gpu.checkModes(CanvasScene.self)
    }

    @Test func canvasFilterModes() throws {
        let gpu = try AssetSceneGPU()
        try gpu.checkModes(CanvasFilterScene.self)
    }

    @Test func deckSplitModesAndMixEndpoints() throws {
        let gpu = try AssetSceneGPU()
        try gpu.checkModes(DeckSplitScene.self)
        let scene = try DeckSplitScene(device: gpu.device, library: gpu.library)
        let assets = [AssetSceneInput.deckA: gpu.imageA, AssetSceneInput.deckB: gpu.imageB]
        var deck = DeckState()
        deck.mixPosition = 0
        let left = try gpu.frame(scene, context: gpu.context(assets: assets, deck: deck))
        deck.mixPosition = 1
        let right = try gpu.frame(scene, context: gpu.context(assets: assets, deck: deck))
        deck.mixPosition = 0.5
        let center = try gpu.frame(scene, context: gpu.context(assets: assets, deck: deck))
        #expect(left.distance(to: right) > 0.15)
        let a = try #require(left.pixels.first)
        let b = try #require(right.pixels.first)
        let both = try #require(center.pixels.first)
        #expect(abs(both - (a + b) * 0.5) < 0.002)

        deck.a.isPlaying = true
        deck.a.fader = 0.7
        deck.b.fader = 1
        let level = try gpu.frame(scene, context: gpu.context(mode: "deck-level", assets: assets, deck: deck))
        #expect(level.distance(to: left) == 0)
        let oneDeck = try gpu.frame(scene, context: gpu.context(assets: [AssetSceneInput.deckA: gpu.imageA],
                                                               deck: DeckState()))
        #expect(oneDeck.distance(to: left) == 0)
    }

    @Test func objectModesAndPreparedMesh() throws {
        let gpu = try AssetSceneGPU()
        try gpu.checkModes(ObjectScene.self)
        let scene = try ObjectScene(device: gpu.device, library: gpu.library)
        let context = gpu.context()
        let fallback = try gpu.frame(scene, context: context)
        let custom = try ObjectMesh(device: gpu.device,
                                    positions: [SIMD3(-1, -1, 0), SIMD3(1, -1, 0), SIMD3(0, 1, 0)],
                                    indices: [0, 1, 2])
        try scene.setMesh(id: "model", from: MeshProvider(mesh: custom))
        let loaded = try gpu.frame(scene, context: context)
        loaded.validate()
        #expect(fallback.distance(to: loaded) > 0.014)
        try scene.setMesh(nil)
        #expect(try gpu.frame(scene, context: context).distance(to: fallback) == 0)
    }

    @Test func shaderFallbackAndCompiledProgram() throws {
        let gpu = try AssetSceneGPU()
        try gpu.checkModes(ShaderScene.self)
        let scene = try ShaderScene(device: gpu.device, library: gpu.library)
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        \(ShaderProgram.metalInterface)
        fragment float4 fixture(OOShaderRaster in [[stage_in]], constant OOShaderUniforms &u [[buffer(0)]],
                                constant float4 *inputs [[buffer(1)]],
                                texture2d<float> canvas [[texture(0)]], texture2d<float> spectrum [[texture(1)]],
                                texture2d<float> previous [[texture(2)]], texture2d<float> extra [[texture(3)]]) {
            constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
            return float4(inputs[0].x + u.kick * 0.2 + in.uv.x * 0.1,
                          canvas.sample(s, in.uv).g * 0.2 + spectrum.sample(s, in.uv).g * 0.2,
                          previous.sample(s, in.uv).b * 0.3 + extra.sample(s, in.uv).b * 0.3, 1);
        }
        """
        let library = try gpu.device.makeLibrary(source: source, options: nil)
        let program = try ShaderProgram(device: gpu.device, vertexLibrary: gpu.library, fragmentLibrary: library,
                                        fragmentName: "fixture", inputs: [
                                            .float(Param(id: "signal", name: "Signal", default: 0.25, min: 0, max: 1)),
                                            .image(slot: "extra"),
                                        ])
        try scene.setProgram(id: "shader", from: ProgramProvider(program: program))
        let assets = [AssetSceneInput.inputImage: gpu.imageA, AssetSceneInput.spectrum: gpu.imageB,
                      AssetSceneInput.previousFrame: gpu.imageA, "extra": gpu.imageB]
        let idle = try gpu.frame(scene, context: gpu.context(assets: assets))
        idle.validate()
        #expect(abs(idle.pixels[0] - 0.25) < 0.002)
        #expect(idle.pixels[1] > 0.16)
        #expect(idle.pixels[2] > 0.23)
        let kick = try gpu.frame(scene, context: gpu.context(kick: 1, assets: assets))
        #expect(kick.distance(to: idle) > 0.06)
        let modulated = try gpu.frame(scene, context: gpu.context(assets: assets, params: ["signal": .scalar(0.6)]))
        #expect(abs(modulated.pixels[0] - 0.6) < 0.002)
        #expect(throws: AssetSceneError.self) {
            try ShaderProgram(device: gpu.device, vertexLibrary: gpu.library, fragmentLibrary: library,
                              fragmentName: "missing")
        }
        try scene.setProgram(id: "missing", from: ProgramProvider(program: nil))
        #expect(try gpu.frame(scene, context: gpu.context(assets: assets)).distance(to: idle) == 0)
    }

    @Test func canvasFXChainMixPass() throws {
        let gpu = try AssetSceneGPU()
        let mix = try CanvasFXMix(device: gpu.device, library: gpu.library)
        var frames: [AssetSceneFrame] = []
        for value: Float in [0, 1, 0.25] {
            let command = try #require(gpu.queue.makeCommandBuffer())
            #expect(mix.encode(context: gpu.context(params: [.complexity: .scalar(value)]),
                               dry: gpu.imageA, wet: gpu.imageB, into: command, target: gpu.target))
            frames.append(try gpu.finish(command))
        }
        let a = frames[0].pixels[0], b = frames[1].pixels[0]
        #expect(abs(frames[2].pixels[0] - (0.75 * a + 0.25 * b)) < 0.002)
    }

    @Test func canvasControlsAndEmptySource() throws {
        let gpu = try AssetSceneGPU()
        let scene = try CanvasScene(device: gpu.device, library: gpu.library)
        let assets = ["photo": gpu.imageA]
        let binding: [ParamID: ParamValue] = [ParamID(rawValue: AssetSceneInput.source): .choice("photo")]
        let clean = try gpu.frame(scene, context: gpu.context(assets: assets, params: binding))
        let alias = try gpu.frame(scene, context: gpu.context(assets: [AssetSceneInput.source: gpu.imageA]))
        #expect(clean.distance(to: alias) == 0)
        for control: (ParamID, Float) in [(.fill, 0), (.edge, 1), (.density, 0)] {
            var params = binding
            params[control.0] = .scalar(control.1)
            let bypass = try gpu.frame(scene, context: gpu.context(mode: "solar", assets: assets, params: params))
            #expect(bypass.distance(to: clean) == 0)
        }
        var params = binding
        params[.edge] = .scalar(0.5)
        let swiped = try gpu.frame(scene, context: gpu.context(mode: "solar", assets: assets, params: params))
        #expect(swiped.pixels[0] == clean.pixels[0])
        #expect(swiped.distance(to: clean) > 0.01)
        params[.shape] = .scalar(1)
        let contained = try gpu.frame(scene, context: gpu.context(assets: assets, params: params))
        #expect(contained.pixels[0] == 0)

        let empty = try gpu.frame(scene, context: gpu.context())
        empty.validate()
        #expect(empty.distance(to: clean) > 0.03)
    }

    @Test func canvasHistoryUsesEarlierFramesAndResetsOnRebinding() throws {
        let gpu = try AssetSceneGPU()
        let scene = try CanvasScene(device: gpu.device, library: gpu.library)
        for mode in ["wall", "melt", "mosh", "slitscan"] {
            let assets = [AssetSceneInput.inputImage: gpu.imageA]
            _ = try gpu.frame(scene, context: gpu.context(mode: mode, assets: assets))
            let current = [AssetSceneInput.inputImage: gpu.imageB]
            let temporal = try gpu.frame(scene, context: gpu.context(mode: mode, time: 1_150_000_000, assets: current))
            let binding: [ParamID: ParamValue] = [ParamID(rawValue: AssetSceneInput.inputImage): .choice("new")]
            let reset = try gpu.frame(scene, context: gpu.context(mode: mode, time: 1_150_000_000,
                                                                 assets: ["new": gpu.imageB], params: binding))
            #expect(temporal.distance(to: reset) > 0.008, Comment(rawValue: mode))
        }
    }
}

@Test func canvasModeNavigationAndFXControl() {
    let descriptor = CanvasScene.descriptor
    #expect(descriptor.modes.count == 21)
    #expect(CanvasFilterScene.descriptor.modes.count == 17)
    #expect(AssetSceneInput.adjacentMode(in: descriptor, from: "clean", forward: false) == "kaleido")
    #expect(AssetSceneInput.adjacentMode(in: descriptor, from: "kaleido", forward: true) == "clean")
    #expect(AssetSceneInput.adjacentMode(in: descriptor, from: nil, forward: true) == "clean")
    let time = SignalTime(nanoseconds: 0)
    let context = FrameContext(signals: SignalSnapshot(), params: [.complexity: .scalar(0.3)], time: time)
    #expect(CanvasScene.fxChainMix(in: context) == 0.3)
}

private struct MeshProvider: ObjectMeshProvider {
    let mesh: ObjectMesh
    func objectMesh(for id: AssetID) -> ObjectMesh? { id == "model" ? mesh : nil }
}

private struct ProgramProvider: ShaderProgramProvider {
    let program: ShaderProgram?
    func shaderProgram(for id: AssetID) -> ShaderProgram? { id == "shader" ? program : nil }
}

struct AssetSceneFrame {
    let pixels: [Float]
    let seconds: Double

    func distance(to other: Self) -> Float {
        zip(pixels, other.pixels).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(pixels.count)
    }

    func validate(_ name: String = "") {
        #expect(pixels.allSatisfy { $0.isFinite }, Comment(rawValue: name))
        #expect(pixels.reduce(0) { $0 + abs($1) } / Float(pixels.count) > 0.009, Comment(rawValue: name))
    }
}

final class AssetSceneGPU {
    let device: any MTLDevice
    let library: any MTLLibrary
    let queue: any MTLCommandQueue
    let imageA: any MTLTexture
    let imageB: any MTLTexture
    let target: any MTLTexture

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        library = try AssetSceneLibrary.make(device: device)
        queue = try #require(device.makeCommandQueue())
        imageA = try Self.image(device, alternate: false)
        imageB = try Self.image(device, alternate: true)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1920, height: 1080, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        target = try #require(device.makeTexture(descriptor: descriptor))
    }

    func context(mode: String? = nil, time: UInt64 = 1_000_000_000, kick: Float = 0,
                 assets: [AssetID: any MTLTexture] = [:], params: [ParamID: ParamValue] = [:],
                 deck: DeckState? = nil) -> FrameContext {
        let now = SignalTime(nanoseconds: time)
        var audio = AudioFeatures()
        audio.kick = kick
        var params = params
        if let mode { params[AssetSceneInput.mode] = .choice(mode) }
        return FrameContext(signals: SignalSnapshot(audio: SignalSample(audio, at: now),
                                                   decks: deck.map { SignalSample($0, at: now) }),
                            params: params, time: now, assets: assets)
    }

    func frame(_ scene: any VisualScene, context: FrameContext) throws -> AssetSceneFrame {
        scene.update(context: context)
        let command = try #require(queue.makeCommandBuffer())
        scene.encode(into: command, target: target)
        return try finish(command)
    }

    func finish(_ command: any MTLCommandBuffer) throws -> AssetSceneFrame {
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed, Comment(rawValue: String(describing: command.error)))
        // Read the floating-point output so NaNs cannot hide in an integer pixel format.
        var channelValues: [Float] = []
        var row = [UInt16](repeating: 0, count: target.width * 4)
        var alphaIsFinite = true
        for y in stride(from: 0, to: target.height, by: 13) {
            row.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!, bytesPerRow: target.width * 8,
                                from: MTLRegionMake2D(0, y, target.width, 1), mipmapLevel: 0)
            }
            for x in stride(from: 0, to: target.width, by: 11) {
                for channel in 0..<3 { channelValues.append(Float(Float16(bitPattern: row[x * 4 + channel]))) }
                alphaIsFinite = alphaIsFinite && Float16(bitPattern: row[x * 4 + 3]).isFinite
            }
        }
        #expect(alphaIsFinite)
        return AssetSceneFrame(pixels: channelValues, seconds: command.gpuEndTime - command.gpuStartTime)
    }

    func checkModes(_ type: any VisualScene.Type) throws {
        let scene = try type.init(device: device, library: library)
        scene.resize(to: CGSize(width: 1920, height: 1080), scale: 1)
        var idleFrames: [AssetSceneFrame] = []
        for mode in type.descriptor.modes {
            let assets = [AssetSceneInput.inputImage: imageA, AssetSceneInput.deckA: imageA,
                          AssetSceneInput.deckB: imageB]
            // Warm pipelines and prime any scene history before checking frame time.
            _ = try frame(scene, context: context(mode: mode, time: 1_000_000_000, assets: assets))
            let idle = try frame(scene, context: context(mode: mode, time: 1_100_000_000, assets: assets))
            let kick = try frame(scene, context: context(mode: mode, time: 1_100_000_000, kick: 1, assets: assets))
            let after = try frame(scene, context: context(mode: mode, time: 1_200_000_000, assets: assets))
            idle.validate(mode)
            kick.validate(mode)
            after.validate(mode)
            #expect(idle.distance(to: kick) > 0.0015, Comment(rawValue: mode))
            // Mosh moves pixels along motion in the source, so on a still photo it only drifts
            // faintly by design (SPEC §8.3); it is checked for kick response above instead.
            if !idleFrames.isEmpty && type != DeckSplitScene.self && mode != "mosh" {
                #expect(idleFrames.allSatisfy { $0.distance(to: idle) > 0.002 }, Comment(rawValue: mode))
            }
            let median = [idle.seconds, kick.seconds, after.seconds].sorted()[1]
            #expect(median > 0 && median < 1 / 60.0,
                    Comment(rawValue: "\(device.name) • \(mode): \(median * 1000) ms GPU"))
            idleFrames.append(idle)
        }
    }

    private static func image(_ device: any MTLDevice, alternate: Bool) throws -> any MTLTexture {
        let width = 192, height = 144
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        var pixels: [SIMD4<UInt8>] = []
        for y in 0..<height {
            for x in 0..<width {
                let stripe = (x / 19 + y / 17).isMultiple(of: 2) ? 41 : 0
                let a = UInt8(26 + x * 173 / width + stripe)
                let b = UInt8(37 + y * 119 / height - stripe / 2)
                let c = UInt8(68 + (x + y) % 41 * 4)
                pixels.append(alternate ? SIMD4(251 - a, 255 - b, 255 - c, 255) : SIMD4(a, b, c, 255))
            }
        }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
    }
}
