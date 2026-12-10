import Foundation
import Metal
import OOCore

public final class CanvasScene: VisualScene {
    private static let wet = sceneParam(.fill, "Effect Mix", 1)
    private static let chain = sceneParam(.complexity, "FX Chain Mix", 1)
    private static let swipe = sceneParam(.edge, "Swipe", 0)
    private static let fit = sceneParam(.shape, "Fit", 0)
    private static let speed = sceneParam(.speed, "Speed", 1, max: 4)
    private static let amount = sceneParam(.density, "Amount", 0.65)

    public static let descriptor = SceneDescriptor(
        id: "canvas", name: "Canvas", category: "Assets",
        params: [wet, chain, swipe, fit, speed, amount],
        modes: ["clean", "warp", "spiral", "infinity", "corridor", "rooms", "planet", "wall",
                "melt", "shatter", "split", "terrain", "crawl", "mosh", "sort", "slitscan",
                "poster", "solar", "halftone", "tape", "kaleido"]
    )

    /// Apply this wet fraction between the pre-chain and post-chain textures in the compositor.
    public static func fxChainMix(in context: FrameContext) -> Float { context.assetScalar(chain) }

    private let renderer: MediaPass
    private let history: CanvasHistory
    private let sorter: CanvasSort
    private var sourceID: ParamValue?
    private var mode: UInt32 = 0

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooCanvas")
        renderer = try MediaPass(device: device, library: library, fragment: "ooCanvas")
        history = try CanvasHistory(device: device, library: library)
        sorter = try CanvasSort(device: device, library: library)
    }

    public func resize(to size: CGSize, scale: Float) { history.reset() }

    public func update(context: FrameContext) {
        let selection = context.params[ParamID(rawValue: AssetSceneInput.source)]
            ?? context.params[ParamID(rawValue: AssetSceneInput.inputImage)]
        let nextMode = context.assetMode(in: Self.descriptor)
        if nextMode != mode || selection != sourceID { history.reset() }
        mode = nextMode
        sourceID = selection
        renderer.update(context: context, mode: mode, fit: Self.fit, speed: Self.speed, amount: Self.amount)
        renderer.uniforms.wet = context.assetScalar(Self.wet)
        renderer.uniforms.swipe = context.assetScalar(Self.swipe)
    }

    public func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        var auxiliary: (any MTLTexture)?
        renderer.uniforms.historyCount = 0
        if [7, 8, 13, 15].contains(mode), renderer.uniforms.wet > 0, renderer.uniforms.swipe < 1 {
            let source = renderer.readable(renderer.source, target: target)
            history.capture(source: source, time: renderer.uniforms.time, into: commandBuffer)
            renderer.uniforms.historyCount = UInt32(history.count)
            renderer.uniforms.historyHead = UInt32(history.head)
            renderer.uniforms.historyCapacity = UInt32(CanvasHistory.capacity)
        } else if mode == 14, renderer.uniforms.wet > 0, renderer.uniforms.swipe < 1 {
            auxiliary = sorter.encode(source: renderer.readable(renderer.source, target: target),
                                      target: target, uniforms: renderer.uniforms, into: commandBuffer)
        }
        renderer.encode(into: commandBuffer, target: target, history: history.texture,
                        auxiliary: auxiliary ?? sorter.placeholder, hasSorted: auxiliary != nil)
    }
}

public final class CanvasFilterScene: VisualScene {
    private static let wet = sceneParam(.fill, "Effect Mix", 1)
    private static let fit = sceneParam(.shape, "Fit", 0)
    private static let amount = sceneParam(.density, "Amount", 0.7)
    private static let speed = sceneParam(.speed, "Speed", 1, max: 4)

    public static let descriptor = SceneDescriptor(
        id: "canvas-filter", name: "Canvas Filter", category: "Assets",
        params: [wet, fit, amount, speed],
        modes: ["ascii", "dither", "1-bit", "led-wall", "crt", "thermal", "night-vision", "edge",
                "duotone", "chrome", "holo", "pixel", "glass", "voxel", "bokeh", "matrix rain", "smoke"]
    )

    private let renderer: MediaPass

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooCanvasFilter")
        renderer = try MediaPass(device: device, library: library, fragment: "ooCanvasFilter")
    }

    public func resize(to size: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        renderer.update(context: context, mode: context.assetMode(in: Self.descriptor),
                        fit: Self.fit, speed: Self.speed, amount: Self.amount)
        renderer.uniforms.wet = context.assetScalar(Self.wet)
    }

    public func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        renderer.encode(into: commandBuffer, target: target)
    }
}

public final class DeckSplitScene: VisualScene {
    private static let fit = sceneParam(.shape, "Fit", 0)
    private static let amount = sceneParam(.density, "Kick Zoom", 0.65)
    private static let speed = sceneParam(.speed, "Ambient Motion", 1, max: 4)

    public static let descriptor = SceneDescriptor(
        id: "deck-split", name: "Deck Split", category: "Assets",
        params: [fit, amount, speed], modes: ["crossfader", "deck-level"]
    )

    private let renderer: MediaPass

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooDeckSplit")
        renderer = try MediaPass(device: device, library: library, fragment: "ooDeckSplit")
    }

    public func resize(to size: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        let mode = context.assetMode(in: Self.descriptor)
        renderer.update(context: context, mode: mode, fit: Self.fit, speed: Self.speed, amount: Self.amount)
        renderer.source = AssetSceneInput.texture(AssetSceneInput.deckA, in: context)
        renderer.secondary = AssetSceneInput.texture(AssetSceneInput.deckB, in: context)
        let decks = context.signals.decks?.value ?? DeckState()
        // Each media side follows the loudest playing channel that drives it (1 and 3 left, 2 and 4 right by default).
        var a: Float = 0, b: Float = 0
        for deck in DeckID.allCases where decks[deck: deck].isPlaying {
            let level = finiteUnit(decks[deck: deck].fader)
            if decks.lookSide(of: deck) == .right { b = max(b, level) } else { a = max(a, level) }
        }
        renderer.uniforms.deckMix = mode == 1 && a + b > 0 ? b / (a + b) : finiteUnit(decks.mixPosition)
    }

    public func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        renderer.encode(into: commandBuffer, target: target)
    }
}

private struct MediaUniforms {
    var palette = AssetPalette()
    var size = SIMD2<Float>(1, 1)
    var sourceAspect: Float = 1
    var secondaryAspect: Float = 1
    var time: Float = 0
    var speed: Float = 1
    var kick: Float = 0
    var amount: Float = 0.65
    var fit: Float = 0
    var wet: Float = 1
    var swipe: Float = 0
    var deckMix: Float = 0.5
    var mode: UInt32 = 0
    var hasSource: UInt32 = 0
    var hasSecondary: UInt32 = 0
    var hasSorted: UInt32 = 0
    var historyCount: UInt32 = 0
    var historyHead: UInt32 = 0
    var historyCapacity: UInt32 = 1
    var padding: UInt32 = 0

    mutating func configure(source: (any MTLTexture)?, secondary: (any MTLTexture)? = nil,
                            target: any MTLTexture) {
        size = SIMD2(Float(target.width), Float(target.height))
        sourceAspect = source.map { Float($0.width) / Float($0.height) } ?? size.x / size.y
        secondaryAspect = secondary.map { Float($0.width) / Float($0.height) } ?? size.x / size.y
        hasSource = source == nil ? 0 : 1
        hasSecondary = secondary == nil ? 0 : 1
    }
}

private final class MediaPass {
    let device: any MTLDevice
    private let pipelines: [MTLPixelFormat: any MTLRenderPipelineState]
    private let placeholder: any MTLTexture
    private let usesDecks: Bool
    private var clock = AssetSceneClock()
    var uniforms = MediaUniforms()
    var source: (any MTLTexture)?
    var secondary: (any MTLTexture)?

    init(device: any MTLDevice, library: any MTLLibrary, fragment: String) throws {
        self.device = device
        usesDecks = fragment == "ooDeckSplit"
        pipelines = try AssetPass.pipelines(device: device, library: library, fragment: fragment)
        placeholder = try AssetPass.placeholder(device: device)
    }

    func update(context: FrameContext, mode: UInt32, fit: Param, speed: Param, amount: Param) {
        source = AssetSceneInput.texture(AssetSceneInput.source, in: context)
            ?? AssetSceneInput.texture(AssetSceneInput.inputImage, in: context)
        uniforms.mode = mode
        uniforms.palette = AssetPalette(context.palette)
        uniforms.time = clock.elapsed(at: context.time)
        uniforms.speed = context.assetScalar(speed)
        uniforms.amount = context.assetScalar(amount)
        uniforms.fit = context.assetScalar(fit)
        uniforms.kick = AssetSceneClock.kick(in: context)
    }

    func readable(_ texture: (any MTLTexture)?, target: any MTLTexture) -> (any MTLTexture)? {
        guard let texture, texture !== target, texture.device === device, texture.textureType == .type2D
        else { return nil }
        return texture
    }

    func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture,
                history: (any MTLTexture)? = nil, auxiliary: (any MTLTexture)? = nil, hasSorted: Bool = false) {
        guard let pipeline = pipelines[target.pixelFormat],
              let encoder = AssetPass.encoder(commandBuffer, target: target, pipeline: pipeline)
        else { return }
        let a = readable(source, target: target)
        let b = readable(secondary, target: target)
        uniforms.configure(source: a, secondary: b, target: target)
        uniforms.hasSorted = hasSorted ? 1 : 0
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MediaUniforms>.stride, index: 0)
        encoder.setFragmentTexture(a ?? placeholder, index: 0)
        if let history { encoder.setFragmentTexture(history, index: 1) }
        if let auxiliary { encoder.setFragmentTexture(auxiliary, index: 2) }
        if usesDecks { encoder.setFragmentTexture(b ?? placeholder, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

private final class CanvasHistory {
    static let capacity = 12
    private let pipeline: any MTLRenderPipelineState
    private let device: any MTLDevice
    private(set) var texture: any MTLTexture
    private(set) var head = 0
    private(set) var count = 0
    private var capturedAt: Float?

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        self.device = device
        guard let pipeline = try AssetPass.pipelines(device: device, library: library, fragment: "ooCanvasCapture",
                                                     formats: [.rgba8Unorm])[.rgba8Unorm],
              let texture = Self.allocate(device: device, width: 1, height: 1)
        else { throw AssetSceneError.allocationFailed }
        self.pipeline = pipeline
        self.texture = texture
    }

    private static func allocate(device: any MTLDevice, width: Int, height: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = capacity
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        return device.makeTexture(descriptor: descriptor)
    }

    func reset() {
        count = 0
        head = 0
        capturedAt = nil
    }

    func capture(source: (any MTLTexture)?, time: Float, into command: any MTLCommandBuffer) {
        guard let source else { reset(); return }
        let scale = min(1, 480.0 / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        if texture.width != width || texture.height != height {
            reset()
            guard let allocated = Self.allocate(device: device, width: width, height: height) else { return }
            texture = allocated
        }
        if let capturedAt {
            if time < capturedAt { reset() }
            else if time - capturedAt < 1 / 15.0 { return }
        }
        let next = count == 0 ? 0 : (head + 1) % Self.capacity
        guard let encoder = AssetPass.encoder(command, target: texture, pipeline: pipeline, slice: next)
        else { return }
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        head = next
        count = min(Self.capacity, count + 1)
        capturedAt = time
    }
}

private final class CanvasSort {
    private let device: any MTLDevice
    private let pipeline: any MTLComputePipelineState
    let placeholder: any MTLTexture
    private var texture: any MTLTexture

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        self.device = device
        pipeline = try device.makeComputePipelineState(function: assetFunction(library, "ooCanvasSort"))
        placeholder = try AssetPass.placeholder(device: device)
        texture = placeholder
    }

    func encode(source: (any MTLTexture)?, target: any MTLTexture, uniforms: MediaUniforms,
                into command: any MTLCommandBuffer) -> (any MTLTexture)? {
        // Sort 8 samples per worker. Cap the intermediate resolution independently of output size.
        let scale = min(1, 640.0 / Double(max(target.width, target.height)))
        let width = max(8, Int(Double(target.width) * scale) / 8 * 8)
        let height = max(1, Int(Double(target.height) * scale))
        if texture.width != width || texture.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            guard let allocated = device.makeTexture(descriptor: descriptor) else { return nil }
            texture = allocated
        }
        guard let encoder = command.makeComputeCommandEncoder() else { return nil }
        var values = uniforms
        values.configure(source: source, target: target)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source ?? placeholder, index: 0)
        encoder.setTexture(texture, index: 1)
        encoder.setBytes(&values, length: MemoryLayout<MediaUniforms>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: width / 8, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
        encoder.endEncoding()
        return texture
    }
}

/// Compositor pass for Canvas's FX Chain Mix control. The compositor can route the dry or
/// wet texture directly at the endpoints and use this pass between them.
public final class CanvasFXMix {
    private let pipelines: [MTLPixelFormat: any MTLRenderPipelineState]

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooCanvasFXMix")
        pipelines = try AssetPass.pipelines(device: device, library: library, fragment: "ooCanvasFXMix")
    }

    @discardableResult
    public func encode(context: FrameContext, dry: any MTLTexture, wet: any MTLTexture,
                       into command: any MTLCommandBuffer, target: any MTLTexture) -> Bool {
        guard dry !== target, wet !== target, dry.device === target.device, wet.device === target.device,
              dry.textureType == .type2D, wet.textureType == .type2D,
              let pipeline = pipelines[target.pixelFormat],
              let encoder = AssetPass.encoder(command, target: target, pipeline: pipeline)
        else { return false }
        var mix = CanvasScene.fxChainMix(in: context)
        encoder.setFragmentBytes(&mix, length: MemoryLayout<Float>.size, index: 0)
        encoder.setFragmentTexture(dry, index: 0)
        encoder.setFragmentTexture(wet, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
