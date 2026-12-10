import Foundation
import Metal
import OOCore
import OSLog

/// A serial encoder for one output. Submit its command buffers in order on the same
/// queue and consume status after completion, before submitting another frame.
public final class MetalFrameGraph: FrameGraph {
    public var program: RenderLook
    public var preview: RenderLook?
    public var assignment: RenderAssignment = .program
    public var flashLimitMode: FlashLimitMode = .strict
    public var governor = RenderPerformanceGovernor()
    public var onProblem: ((String) -> Void)?

    private let pipelines: RenderPipelines
    private let histogram: any MTLBuffer
    private let gain: any MTLBuffer
    private let tiles: any MTLBuffer
    private let flashState: any MTLBuffer
    private let logger = Logger(subsystem: OOLog.subsystem, category: "Renderer")
    private var pendingTake: TransitionSettings?
    private var take: BlendProgress?
    private var deckMix = DeckMix()
    private var previewMix = DeckMix()
    private var paletteFade = PaletteFade()
    private var previewPalette = PaletteFade()
    private var panicStarted: SignalTime?
    private var pendingPanic = false

    private var targets: [String: any MTLTexture] = [:]
    private var resizedScenes: [ObjectIdentifier: SceneSize] = [:]
    private var width = 0
    private var height = 0
    private var feedbackFront: (any MTLTexture)?
    private var outputFront: (any MTLTexture)?
    private var size = CGSize.zero
    private var startTime: SignalTime?
    private var lastTime: SignalTime?
    private var consecutiveEncodingErrors = 0

    private struct SceneSize: Equatable {
        let pixels: CGSize
        let scale: Float
    }

    public init(pipelines: RenderPipelines, program: RenderLook) throws {
        self.pipelines = pipelines
        self.program = program
        func buffer(_ length: Int, _ label: String) throws -> any MTLBuffer {
            guard let buffer = pipelines.device.makeBuffer(length: length, options: .storageModeShared) else {
                throw RenderError.texture(label)
            }
            buffer.label = label
            buffer.contents().initializeMemory(as: UInt8.self, repeating: 0, count: length)
            return buffer
        }
        histogram = try buffer(32 * MemoryLayout<UInt32>.stride, "Luminance histogram")
        gain = try buffer(MemoryLayout<Float>.stride, "Exposure gain")
        gain.contents().storeBytes(of: Float(1), as: Float.self)
        tiles = try buffer(32 * 18 * 32, "Flash measurement tiles")
        flashState = try buffer(16 * MemoryLayout<Float>.stride, "Flash limiter state")
        flashState.contents().storeBytes(of: Float(-1), as: Float.self)
    }

    public func resize(to size: CGSize, scale: Float) {
        self.size = size
        governor.setMaximumScale(scale)
    }

    /// Takes a snapshot of timing on the next encoded frame. Edit Preview until the Take is queued.
    public func takePreview(_ settings: TransitionSettings = TransitionSettings()) {
        if preview != nil && take == nil { pendingTake = settings }
    }

    /// Restores preset effect settings supplied by the caller. Drops transient FX and fades up in one second.
    public func panic(restoring effects: GlobalEffects) {
        program.effects = effects
        program.effects.strobe = nil
        program.effects.flashWhite = 0
        program.effects.invert = false
        program.effects.blackout = 0
        pendingPanic = true
        pendingTake = nil
        take = nil
    }

    public func completedStatus() -> RenderStatus {
        let state = flashState.contents().assumingMemoryBound(to: Float.self)
        return RenderStatus(quality: governor.quality, flashLimiterActive: state[1] > 0,
                            invalidFrameCount: Int(state[2]), isUsingSafeScene: state[3] == 2 || consecutiveEncodingErrors >= 2)
    }

    public func encode(context: FrameContext, into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        do {
            try encodeFrame(context: context, into: commandBuffer, target: target)
            consecutiveEncodingErrors = 0
        } catch {
            consecutiveEncodingErrors += 1
            report("Frame encoding failed: \(error)")
            encodeFallback(into: commandBuffer, target: target)
        }
    }

    /// Reports failures such as a scene compile or asset load error without disrupting the current Program.
    public func report(_ message: String) {
        logger.error("\(message, privacy: .public)")
        onProblem?(message)
    }

    /// Exposes a recoverable error to headless render clients.
    public func encodeFrame(context input: FrameContext, into commandBuffer: any MTLCommandBuffer,
                            target: any MTLTexture) throws {
        let frame = clockContext(input)
        let frameSize = size == .zero ? CGSize(width: target.width, height: target.height) : size
        let newWidth = Self.dimension(frameSize.width, fallback: target.width, scale: governor.quality.scale)
        let newHeight = Self.dimension(frameSize.height, fallback: target.height, scale: governor.quality.scale)
        if width != newWidth || height != newHeight {
            width = newWidth
            height = newHeight
            targets.removeAll()
        }
        let sceneIDs = [program.a.scene, program.b?.scene, preview?.a.scene, preview?.b?.scene]
            .compactMap { $0 }.map(ObjectIdentifier.init)
        resizedScenes = resizedScenes.filter { sceneIDs.contains($0.key) }

        let dt = lastTime.map { min(0.25, max(0, frame.time.seconds - $0.seconds)) } ?? 1 / 60
        if startTime == nil { startTime = frame.time }
        let elapsed = Float(frame.time.seconds - (startTime ?? frame.time).seconds)

        updateTake(at: frame)
        let outputLook = assignment == .preview ? (preview ?? program) : program
        let activeTake = assignment == .program || assignment == .clean ? take : nil
        let amount = activeTake?.value(at: frame) ?? 0
        let incoming = activeTake == nil ? nil : preview
        let requestedPalette = incoming?.palette ?? (outputLook.palette.isEmpty ? frame.palette : outputLook.palette)
        let palette: [PaletteColor]
        if assignment == .preview {
            palette = previewPalette.colors(for: requestedPalette, at: frame.time)
        } else {
            palette = paletteFade.colors(for: requestedPalette, at: frame.time)
        }

        let firstPosition = resolveMix(outputLook, frame: frame, preview: assignment == .preview)
        let exposureBypass: Float
        var image: any MTLTexture
        var effects = outputLook.effects
        var overlays = outputLook.overlays

        if let incoming, let activeTake, activeTake.style == .crossfade,
           outputLook.b == nil, incoming.b == nil,
           outputLook.a.scene === incoming.a.scene, outputLook.a.pixelFormat == incoming.a.pixelFormat {
            let scene = Self.morph(outputLook.a, incoming.a, amount: amount)
            image = try render(scene, index: "A", frame: frame, palette: palette, commandBuffer: commandBuffer)
            effects = effects.interpolated(to: incoming.effects, progress: amount)
            overlays = amount < 0.5 ? overlays : incoming.overlays
            exposureBypass = scene.bypassAutoExposure ? 1 : 0
        } else {
            let aColor = try composite(outputLook, position: firstPosition, frame: frame, palette: palette,
                                       label: "Composite A", into: commandBuffer)
            image = aColor
            let bypass = Self.exposureBypass(outputLook, position: firstPosition.0)
            if let incoming, let activeTake {
                let incomingPosition = resolveMix(incoming, frame: frame, preview: true)
                let bColor = try composite(incoming, position: incomingPosition, frame: frame, palette: palette,
                                           label: "Composite B", into: commandBuffer, incoming: true)
                let combined = try texture("Take")
                try compose(aColor, bColor, into: combined, position: amount, opacity: 1,
                            blend: .mix, style: activeTake.style, frame: frame, commandBuffer: commandBuffer)
                image = combined
                effects = effects.interpolated(to: incoming.effects, progress: amount)
                overlays = amount < 0.5 ? overlays : incoming.overlays
                exposureBypass = bypass + (Self.exposureBypass(incoming, position: incomingPosition.0) - bypass) * amount
            } else {
                exposureBypass = bypass
            }
        }
        if assignment == .clean { overlays.removeAll() }

        if pendingPanic {
            panicStarted = frame.time
            pendingPanic = false
        }
        if let panicStarted {
            let remaining = 1 - Float(frame.time.seconds - panicStarted.seconds)
            effects.blackout = finiteClamp(remaining, 0...1)
            effects.fade = .fade
            if remaining <= 0 { self.panicStarted = nil }
        }

        image = try applyOverlays(overlays, placement: .refracted, to: image, into: commandBuffer)
        image = try applyGeometry(effects, to: image, elapsed: elapsed, into: commandBuffer)
        image = try applyOverlays(overlays, placement: .skipLens, to: image, into: commandBuffer)
        let feedback = try applyFeedback(effects, to: image, elapsed: dt, into: commandBuffer)
        try measureExposure(feedback, weight: effects.autoExposure ? 1 - exposureBypass : 0, elapsed: dt,
                            into: commandBuffer)
        image = try applyColour(effects, palette: palette, frame: frame, elapsed: elapsed, to: feedback, into: commandBuffer)
        image = try applyOverlays(overlays, placement: .clean, to: image, into: commandBuffer)
        image = try applyFade(effects, to: image, into: commandBuffer)
        let result = try limitFlashes(image, elapsed: elapsed, into: commandBuffer)
        try present(result, into: commandBuffer, target: target)
        outputFront = result
        feedbackFront = feedback
        lastTime = frame.time
    }

    private static func dimension(_ value: CGFloat, fallback: Int, scale: Float) -> Int {
        guard value.isFinite, value >= 1, value <= 16_384 else { return fallback }
        return max(1, Int((value * CGFloat(scale)).rounded()))
    }

    private func clockContext(_ input: FrameContext) -> FrameContext {
        var beat = input.beat.isFinite ? input.beat : 0
        if beat == 0, let tempo = input.signals.tempo, tempo.value.bpm > 0,
           tempo.value.beat.isFinite, tempo.value.bpm.isFinite {
            let offset = min(0.1, max(-0.1, input.time.seconds - tempo.timestamp.seconds))
            beat = tempo.value.beat + offset * tempo.value.bpm / 60
        }
        return FrameContext(signals: input.signals, params: input.params, time: input.time,
                            beat: beat, palette: input.palette, assets: input.assets)
    }

    private func updateTake(at frame: FrameContext) {
        if let settings = pendingTake, let preview {
            take = BlendProgress(settings, sameScene: program.a.look.sceneID == preview.a.look.sceneID, frame: frame)
        }
        pendingTake = nil
        if let take, take.value(at: frame) >= 1, let preview {
            let old = program
            program = preview
            self.preview = old
            swap(&deckMix, &previewMix)
            self.take = nil
        }
    }

    private func resolveMix(_ look: RenderLook, frame: FrameContext, preview: Bool) -> (Float, SceneTransition?) {
        guard look.b != nil else { return (0, nil) }
        if assignment == .sceneA { return (0, nil) }
        if assignment == .sceneB { return (1, nil) }
        if preview { return previewMix.resolve(look: look, frame: frame) }
        return deckMix.resolve(look: look, frame: frame)
    }

    private static func exposureBypass(_ look: RenderLook, position: Float) -> Float {
        let a: Float = look.a.bypassAutoExposure ? 1 : 0
        let b: Float = (look.b?.bypassAutoExposure ?? look.a.bypassAutoExposure) ? 1 : 0
        return a + (b - a) * position
    }

    private static func morph(_ a: RenderScene, _ b: RenderScene, amount: Float) -> RenderScene {
        var result = amount < 0.5 ? a : b
        let defaults = type(of: a.scene).descriptor.params
        for parameter in defaults {
            let start = a.look.params[parameter.id] ?? .scalar(parameter.default)
            let end = b.look.params[parameter.id] ?? .scalar(parameter.default)
            if case let .scalar(x) = start, case let .scalar(y) = end {
                result.look.params[parameter.id] = .scalar(x + (y - x) * amount)
            }
        }
        return result
    }

    private func render(_ slot: RenderScene, index: String, frame: FrameContext, palette: [PaletteColor],
                        commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let target = try texture("Scene " + index, format: slot.pixelFormat, scene: true)
        let sceneSize = SceneSize(pixels: CGSize(width: width, height: height), scale: governor.quality.scale)
        let id = ObjectIdentifier(slot.scene)
        if resizedScenes[id] != sceneSize {
            slot.scene.resize(to: sceneSize.pixels, scale: sceneSize.scale)
            resizedScenes[id] = sceneSize
        }
        slot.scene.update(context: slot.context(from: frame, palette: palette, particleScale: governor.quality.particleScale))
        slot.scene.encode(into: commandBuffer, target: target)
        return target
    }

    private func composite(_ look: RenderLook, position: (Float, SceneTransition?), frame: FrameContext,
                           palette: [PaletteColor], label: String, into commandBuffer: any MTLCommandBuffer,
                           incoming: Bool = false) throws -> any MTLTexture {
        let opacity = assignment == .sceneB ? 1 : finiteClamp(look.layerOpacity, 0...1)
        let suffix = incoming ? " Incoming" : ""
        if let b = look.b, position.0 >= 1, opacity >= 1 {
            return try render(b, index: "B" + suffix, frame: frame, palette: palette, commandBuffer: commandBuffer)
        }
        let a = try render(look.a, index: "A" + suffix, frame: frame, palette: palette, commandBuffer: commandBuffer)
        guard let second = look.b, position.0 > 0, opacity > 0 else { return a }
        let b = try render(second, index: "B" + suffix, frame: frame, palette: palette, commandBuffer: commandBuffer)
        let target = try texture(label)
        try compose(a, b, into: target, position: position.0, opacity: opacity, blend: look.blend,
                    style: position.1, frame: frame, commandBuffer: commandBuffer)
        return target
    }

    private func compose(_ a: any MTLTexture, _ b: any MTLTexture, into target: any MTLTexture,
                         position: Float, opacity: Float, blend: Look.Layer.Blend, style: SceneTransition?,
                         frame: FrameContext, commandBuffer: any MTLCommandBuffer) throws {
        try compute(pipelines.composition, into: commandBuffer, textures: [a, b, target]) { [self] encoder in
            let seed = Float((frame.time.nanoseconds / 41_666_667) % 4096)
            encoder.setValue(SIMD4(position, opacity, Float(width) / Float(height), seed), at: 0)
            encoder.setValue(SIMD2(blend.shaderIndex, style.map { $0.rawValue + 1 } ?? 0), at: 1)
        }
    }

    private func applyOverlays(_ overlays: [RenderOverlay], placement: OverlayPlacement, to input: any MTLTexture,
                               into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        var image = input
        for overlay in overlays where overlay.placement == placement && overlay.opacity > 0 {
            let result = try workTexture(excluding: image, and: overlay.texture)
            try compute(pipelines.overlay, into: commandBuffer, textures: [image, overlay.texture, result]) { encoder in
                let center = overlay.center
                let size = overlay.size
                encoder.setValue(SIMD4(finiteClamp(center.x, -4...4), finiteClamp(center.y, -4...4),
                                       finiteClamp(size.x, 0.0001...8, fallback: 1),
                                       finiteClamp(size.y, 0.0001...8, fallback: 1)), at: 0)
                encoder.setValue(SIMD4(finiteClamp(overlay.angle, -100...100), finiteClamp(overlay.opacity, 0...1),
                                       overlay.premultiplied ? 1 : 0, 0), at: 1)
            }
            image = result
        }
        return image
    }

    private func applyGeometry(_ fx: GlobalEffects, to image: any MTLTexture, elapsed: Float,
                               into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let geometry = SIMD4(finiteClamp(fx.symmetry, 0...12), finiteClamp(fx.tiles, 1...32, fallback: 1),
                             finiteClamp(fx.twist, -1...1), finiteClamp(fx.slice, -1...1))
        let spin = (elapsed * finiteClamp(fx.spin, -4...4)).truncatingRemainder(dividingBy: 1)
        let lens = SIMD4(spin, finiteClamp(fx.lensAmount, 0...1), elapsed, Float(width) / Float(height))
        guard geometry != SIMD4(0, 1, 0, 0) || spin != 0 || lens.y > 0 else { return image }
        let result = try workTexture(excluding: image)
        try compute(pipelines.geometry, into: commandBuffer, textures: [image, result]) { encoder in
            encoder.setValue(geometry, at: 0)
            encoder.setValue(lens, at: 1)
            encoder.setValue(fx.lens.rawValue, at: 2)
        }
        return result
    }

    private func applyFeedback(_ fx: GlobalEffects, to image: any MTLTexture, elapsed: Double,
                               into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let result = try texture("Feedback 0", alternate: "Feedback 1", excluding: feedbackFront)
        let steps = Float(elapsed * 60)
        let trails = SIMD4(feedbackFront == nil ? 0 : pow(finiteClamp(fx.trails, 0...0.995), max(0.01, steps)),
                           finiteClamp(fx.feedbackZoom, -0.2...0.2) * steps,
                           finiteClamp(fx.feedbackRotation, -0.1...0.1) * steps,
                           finiteClamp(fx.feedbackHue, -0.1...0.1) * steps)
        try compute(pipelines.feedback, into: commandBuffer, textures: [image, feedbackFront ?? image, result]) {
            $0.setValue(trails, at: 0)
        }
        return result
    }

    private func measureExposure(_ image: any MTLTexture, weight: Float, elapsed: Double,
                                 into commandBuffer: any MTLCommandBuffer) throws {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { throw RenderError.encoder("Histogram clear") }
        blit.fill(buffer: histogram, range: 0..<histogram.length, value: 0)
        blit.endEncoding()
        if weight > 0 {
            try compute(pipelines.histogram, into: commandBuffer, textures: [image], grid: (64, 36)) { [self] in
                $0.setBuffer(histogram, offset: 0, index: 0)
            }
        }
        try compute(pipelines.exposure, into: commandBuffer, textures: [], grid: (1, 1)) { [self] encoder in
            encoder.setBuffer(histogram, offset: 0, index: 0)
            encoder.setBuffer(gain, offset: 0, index: 1)
            encoder.setValue(SIMD2(weight, Float(1 - exp(-elapsed / 1.5))), at: 2)
        }
    }

    private func applyColour(_ fx: GlobalEffects, palette: [PaletteColor], frame: FrameContext, elapsed: Float,
                             to image: any MTLTexture, into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let result = try workTexture(excluding: image)
        let kick = finiteClamp(frame.signals.audio?.value.kick ?? 0, 0...1)
        let heat = SIMD4(finiteClamp(fx.heat, 0...1), finiteClamp(fx.kickFlash, 0...1) * kick,
                         finiteClamp(fx.fringe, 0...1), finiteClamp(fx.brightness, 0.6...2.4, fallback: 1))
        var stops = palette.map { SIMD4($0.red, $0.green, $0.blue, Float(0)) }
        let drift = elapsed * finiteClamp(fx.hueDrift, -1...1)
        if fx.paletteMap > 0 && drift != 0 {
            let phase = drift - floor(drift)
            let original = stops
            for i in stops.indices {
                let position = Float(i) + phase * 5
                let index = Int(position) % 5
                stops[i] = original[index] + (original[(index + 1) % 5] - original[index]) * (position - floor(position))
            }
        }
        let colour = SIMD4(finiteClamp(fx.paletteMap, 0...1), drift.truncatingRemainder(dividingBy: 1),
                           finiteClamp(fx.saturation, 0...3, fallback: 1), finiteClamp(fx.contrast, 0...3, fallback: 1))
        let final = SIMD4(finiteClamp(fx.vignette, 0...1), Strobe.value(rate: fx.strobe, amount: fx.strobeAmount,
                          frame: frame, limiter: flashLimitMode), finiteClamp(fx.flashWhite, 0...1), fx.invert ? 1 : 0)
        let uniforms = [heat, colour, final] + stops
        try compute(pipelines.colour, into: commandBuffer, textures: [image, result]) { [self] encoder in
            uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setBuffer(gain, offset: 0, index: 1)
        }
        return result
    }

    private func applyFade(_ fx: GlobalEffects, to image: any MTLTexture,
                           into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let amount = finiteClamp(fx.blackout, 0...1)
        guard amount > 0 else { return image }
        let result = try workTexture(excluding: image)
        try compute(pipelines.fade, into: commandBuffer, textures: [image, result]) { encoder in
            encoder.setValue(amount, at: 0)
            encoder.setValue(fx.fade.rawValue, at: 1)
        }
        return result
    }

    private func limitFlashes(_ image: any MTLTexture, elapsed: Float,
                              into commandBuffer: any MTLCommandBuffer) throws -> any MTLTexture {
        let result = try texture("Output 0", alternate: "Output 1", excluding: outputFront)
        try compute(pipelines.flashMeasure, into: commandBuffer, textures: [image], grid: (32, 18)) { [self] in
            $0.setBuffer(tiles, offset: 0, index: 0)
        }
        try compute(pipelines.flashDecide, into: commandBuffer, textures: [], grid: (1, 1)) { [self] encoder in
            encoder.setBuffer(tiles, offset: 0, index: 0)
            encoder.setBuffer(flashState, offset: 0, index: 1)
            encoder.setValue(SIMD2(elapsed, Float(flashLimitMode.rawValue)), at: 2)
        }
        try compute(pipelines.flashApply, into: commandBuffer, textures: [image, outputFront ?? image, result]) { [self] in
            $0.setBuffer(flashState, offset: 0, index: 0)
            $0.setBuffer(tiles, offset: 0, index: 1)
        }
        return result
    }

    private func workTexture(excluding image: any MTLTexture, and second: (any MTLTexture)? = nil) throws -> any MTLTexture {
        let first = try texture("Scratch 0")
        if first !== image && first !== second { return first }
        let alternate = try texture("Scratch 1")
        if alternate !== image && alternate !== second { return alternate }
        return try texture("Scratch 2")
    }

    private func texture(_ name: String, alternate: String, excluding image: (any MTLTexture)?) throws -> any MTLTexture {
        let first = try texture(name)
        return first === image ? try texture(alternate) : first
    }

    private func texture(_ name: String, format: MTLPixelFormat = .rgba16Float,
                         scene: Bool = false) throws -> any MTLTexture {
        if let texture = targets[name], texture.pixelFormat == format { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = scene ? [.shaderRead, .shaderWrite, .renderTarget] : [.shaderRead, .shaderWrite]
        guard let texture = pipelines.device.makeTexture(descriptor: descriptor) else { throw RenderError.texture(name) }
        texture.label = name
        targets[name] = texture
        return texture
    }

    private func compute(_ pipeline: any MTLComputePipelineState, into commandBuffer: any MTLCommandBuffer,
                         textures: [any MTLTexture], grid: (Int, Int)? = nil,
                         bindings: ((any MTLComputeCommandEncoder) -> Void)? = nil) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw RenderError.encoder(pipeline.label ?? "Compute") }
        encoder.label = pipeline.label
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        bindings?(encoder)
        dispatch(encoder, pipeline, width: grid?.0 ?? width, height: grid?.1 ?? height)
        encoder.endEncoding()
    }

    private func present(_ image: any MTLTexture, into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) throws {
        guard target.pixelFormat == pipelines.outputPixelFormat else { throw RenderError.pipeline("Output pixel format") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { throw RenderError.encoder("Present") }
        encoder.setRenderPipelineState(pipelines.present)
        encoder.setFragmentTexture(image, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeFallback(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        if let outputFront, consecutiveEncodingErrors == 1,
           (try? present(outputFront, into: commandBuffer, target: target)) != nil { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.06, green: 0.09, blue: 0.14, alpha: 1)
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
    }
}
