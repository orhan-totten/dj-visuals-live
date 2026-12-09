import Foundation
import Metal
import OOCore
import OOMod
import OOOutput
import OORender
import os

struct OutputTarget: Sendable {
    var configuration: OutputConfiguration
    var size: CGSize
    let frames: OutputFrames
}

struct ShowCues: Sendable {
    var blackout = false
    var strobe = false
    var flash = false
    var logo = false
    var invert = false
    var freeze = false
    var kickBoost = false
    var panicAt: SignalTime?
    var dropAt: SignalTime?
}

struct RenderState: Sendable {
    var preview: Look
    var program: Look
    var cues = ShowCues()
    var policy = FlashPolicy.strict
    var takeAt: SignalTime?
    var takeSeconds = 0.0
    var assets: [AssetID: OutputFrame] = [:]
    var outputs: [OutputTarget] = []
    var recording = false
    var recordingOutput: String?
}

struct RenderHealth: Equatable, Sendable {
    var framesPerSecond = 0
    var gpuPercent = 0
    var dropped = 0
    var limiterActive = false
    var scale: Float = 1
    var lastFrame: SignalTime?
    var error: String?
}

final class RenderExchange: Sendable {
    let state: OSAllocatedUnfairLock<RenderState>
    let health = OSAllocatedUnfairLock(initialState: RenderHealth())
    let preview = OutputFrames()
    let program = OutputFrames()

    init(state: RenderState) {
        self.state = OSAllocatedUnfairLock(initialState: state)
    }
}

/// A readiness frame graph for the Phase 0 contracts. Production graphs are supplied
/// by OORender. This adapter keeps the app working with the shared Pulse scene.
private final class FoundationGraph: FrameGraph {
    private let scene = PulseScene()

    func resize(to size: CGSize, scale: Float) { scene.resize(to: size, scale: scale) }

    func encode(context: FrameContext, into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        scene.update(context: context)
        scene.encode(into: commandBuffer, target: target)
    }
}

final class ShowRenderer: @unchecked Sendable {
    private let worker = DispatchQueue(label: "com.onone.visuals.frames", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let blitter: OutputBlitter
    private let exchange: RenderExchange
    private let signals: SignalBus
    private let recorder: MovieRecorder
    private let isStopped = OSAllocatedUnfairLock(initialState: false)

    // Render-queue state.
    private let graph: any FrameGraph = FoundationGraph()
    private let mod: any ModEngine = SignalModPreview()
    private let basePool: OutputTexturePool
    private let monitorPool: OutputTexturePool
    private let previewPool: OutputTexturePool
    private let auxiliaryPool: OutputTexturePool
    private var outputPools: [String: OutputTexturePool] = [:]
    private var syphon: [String: SyphonPublisher] = [:]
    private var input = SignalSnapshot()
    private var inFlight = false
    private var freeze: OutputFrame?
    private var transitionFrame: OutputFrame?
    private var previousBase: OutputFrame?
    private var lastTake: SignalTime?
    private var graphSize = CGSize.zero
    private var lastReport = SignalTime.now
    private var lastReduction = SignalTime.now
    private var frames = 0
    private var missed = 0
    private var gpu: Double = 0
    private var scale: Float = 1
    private var flashStart: SignalTime?
    private var previousHigh = false
    private var lastFlash: SignalTime?
    private var syphonFailures: Set<String> = []

    init?(device: any MTLDevice, blitter: OutputBlitter, exchange: RenderExchange, signals: SignalBus,
          recorder: MovieRecorder) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        self.device = device
        self.blitter = blitter
        self.exchange = exchange
        self.signals = signals
        self.recorder = recorder
        basePool = OutputTexturePool(device: device, capacity: 5)
        monitorPool = OutputTexturePool(device: device)
        previewPool = OutputTexturePool(device: device)
        auxiliaryPool = OutputTexturePool(device: device, capacity: 5)
        timer = DispatchSource.makeTimerSource(queue: worker)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(1))
        timer.setEventHandler { @Sendable [weak self] in autoreleasepool { self?.render() } }
        timer.resume()
    }

    func stop() {
        isStopped.withLock { $0 = true }
        timer.cancel()
    }

    deinit { timer.cancel() }

    private func render() {
        let now = SignalTime.now
        guard !inFlight, let buffer = queue.makeCommandBuffer() else { missed += 1; return }
        let state = exchange.state.withLock { $0 }
        input = signals.snapshot(previous: input)
        let target = state.outputs.first(where: { $0.configuration.assignment == .program })?.size
            ?? CGSize(width: 1920, height: 1080)
        let internalSize = CGSize(width: max(64, floor(target.width * CGFloat(scale))),
                                  height: max(64, floor(target.height * CGFloat(scale))))
        if internalSize != graphSize {
            graph.resize(to: internalSize, scale: scale)
            graphSize = internalSize
        }

        guard let raw = basePool.acquire(width: Int(internalSize.width), height: Int(internalSize.height), at: now),
              let program = monitorPool.acquire(width: Int(target.width), height: Int(target.height), at: now),
              let preview = previewPool.acquire(width: 640, height: 360, at: now) else { missed += 1; return }

        let panic = state.cues.panicAt.map { min(1, max(0, Float(now.seconds - $0.seconds))) } ?? 1
        if state.takeAt != lastTake {
            transitionFrame = state.cues.panicAt == nil || panic == 1 ? previousBase : nil
            lastTake = state.takeAt
        }
        let elapsed = state.takeAt.map { now.seconds - $0.seconds } ?? 0
        let transition = state.takeSeconds > 0 ? Float(1 - min(1, max(0, elapsed / state.takeSeconds))) : 0
        if transition <= 0 { transitionFrame = nil }
        let prior = transitionFrame

        var leases = [raw, program, preview]
        encodeLook(state.program, assets: state.assets, at: now, into: raw, commands: buffer,
                   kickBoost: state.cues.kickBoost && panic == 1)
        encodeLook(state.preview, assets: state.assets, at: now, into: preview, commands: buffer)
        if state.cues.freeze && freeze == nil { freeze = previousBase }
        if !state.cues.freeze { freeze = nil }

        let beat = input.tempo?.value.beat ?? now.seconds * 2
        let tempo = min(300, max(30, input.tempo?.value.bpm ?? 120))
        let subdivision = state.policy == .off ? 4.0 : min(2, floor(150 / tempo))
        let strobe = state.cues.strobe && (beat * max(1, subdivision)).truncatingRemainder(dividingBy: 1) < 0.32
        let dropping = state.cues.dropAt.map { now.seconds - $0.seconds < 0.18 } ?? false
        let wantHigh = (state.cues.flash || strobe || dropping || state.cues.invert || state.cues.logo) && panic == 1
        let flash = controlledFlash(wantHigh, at: now, policy: state.policy)
        let limited = state.policy != .off && ((state.cues.strobe && subdivision < 4) || (wantHigh && !flash))
        let gain: Float = state.cues.blackout ? 0 : panic
        let main = freeze ?? raw
        leases.append(main)
        if let prior { leases.append(prior) }
        let logoAsset = state.program.overlays.first(where: { $0.kind == .emblem })?.assetID.flatMap { state.assets[$0] }
        var picture = main
        let showLogo = flash && state.cues.logo && logoAsset != nil
        if !state.program.overlays.isEmpty, let logoAsset, !showLogo,
           let withLogo = auxiliaryPool.acquire(width: main.texture.width, height: main.texture.height, at: now) {
            blitter.encode(main.texture, to: withLogo.texture, in: buffer, aspect: .stretch,
                           blend: logoAsset.texture, blendAmount: 1, overlay: true)
            leases.append(withLogo)
            leases.append(logoAsset)
            picture = withLogo
        }
        blitter.encode(showLogo ? logoAsset?.texture : picture.texture, to: program.texture, in: buffer, aspect: .fit,
                       gain: gain, invert: state.cues.invert && flash,
                       whiteMix: flash && (state.cues.flash || strobe || dropping) ? 0.78 : 0,
                       blend: prior?.texture, blendAmount: transition)
        if showLogo, let logoAsset { leases.append(logoAsset) }
        previousBase = raw

        let liveIDs = Set(state.outputs.map { $0.configuration.id })
        outputPools = outputPools.filter { liveIDs.contains($0.key) }
        syphon = syphon.filter { liveIDs.contains($0.key) }
        syphonFailures.formIntersection(liveIDs)
        var delivery: [(OutputFrames, OutputFrame)] = []
        var mirrored = program
        var mirroredOutputFound = false
        var recordFrame = program
        for entry in state.outputs {
            let config = entry.configuration
            let source: OutputFrame
            switch config.assignment {
            case .program:
                source = program
            case .preview:
                source = preview
            case .clean:
                source = main
            case .sceneA, .sceneB:
                var look = state.program
                if config.assignment == .sceneB, let layer = look.layer {
                    look.scene = layer.scene
                }
                look.layer = nil
                look.overlays = []
                if config.assignment == .sceneB && state.program.layer == nil {
                    source = main
                } else {
                    guard let isolated = auxiliaryPool.acquire(width: Int(internalSize.width),
                                                               height: Int(internalSize.height), at: now) else { continue }
                    encodeLook(look, assets: state.assets, at: now, into: isolated, commands: buffer)
                    source = isolated
                    leases.append(isolated)
                }
            }
            let pattern = config.testPattern && gain == 1
            let output: OutputFrame
            if config.assignment == .program, !pattern,
               source.texture.width == Int(entry.size.width), source.texture.height == Int(entry.size.height) {
                output = source
            } else {
                let pool = outputPools[config.id] ?? OutputTexturePool(device: device)
                outputPools[config.id] = pool
                guard let composed = pool.acquire(width: Int(entry.size.width), height: Int(entry.size.height), at: now) else {
                    continue
                }
                blitter.encode(source.texture, to: composed.texture, in: buffer, aspect: config.aspect,
                               testPattern: pattern, gain: config.assignment == .program ? 1 : gain)
                output = composed
            }
            if config.assignment == .program, !mirroredOutputFound {
                mirrored = output
                mirroredOutputFound = true
            }
            if state.recordingOutput == config.id { recordFrame = output }
            configureSyphon(config, frame: output, into: buffer)
            delivery.append((entry.frames, output))
        }
        if state.recordingOutput == nil { recordFrame = mirrored }
        let finished = delivery
        let sharedProgram = mirrored
        let recording = recordFrame
        let renderLeases = leases
        inFlight = true
        buffer.addCompletedHandler { @Sendable [weak self] completed in
            let duration = completed.gpuEndTime - completed.gpuStartTime
            let success = completed.status == .completed
            let error = completed.error?.localizedDescription
            self?.worker.async { [weak self] in
                withExtendedLifetime(renderLeases) {
                    guard let self, !self.isStopped.withLock({ $0 }) else { return }
                    self.inFlight = false
                    if success {
                        for (stream, frame) in finished { stream.submit(frame) }
                        self.exchange.preview.submit(preview)
                        self.exchange.program.submit(sharedProgram)
                        if state.recording { self.recorder.publish(recording) }
                        self.report(at: now, gpu: duration, limited: limited)
                    } else {
                        self.missed += 1
                        self.exchange.health.withLock { $0.error = error ?? "The GPU could not complete a frame." }
                    }
                }
            }
        }
        buffer.commit()
    }

    private func encodeLook(_ look: Look, assets: [AssetID: OutputFrame], at time: SignalTime,
                            into frame: OutputFrame, commands: any MTLCommandBuffer, kickBoost: Bool = false) {
        let params = mod.evaluate(base: look.scene.params, slots: look.scene.modSlots, signals: input, at: time)
        let brightness = params[.brightness]?.scalar ?? 1
        if let assetID = look.scene.assets["source"], let texture = assets[assetID]?.texture,
           look.scene.sceneID == "canvas" {
            blitter.encode(texture, to: frame.texture, in: commands, aspect: .fit, gain: brightness)
            return
        }
        if look.scene.sceneID == "black" {
            blitter.encode(nil, to: frame.texture, in: commands, aspect: .fit)
            return
        }
        if look.scene.sceneID == "solid", let color = look.palette.last {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = frame.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(color.red), Double(color.green), Double(color.blue), 1)
            commands.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            return
        }
        var sample = input
        if let audio = sample.audio {
            var value = audio.value
            value.kick = kickBoost ? min(1, value.kick * 2) : min(1, value.kick * (params[.react]?.scalar ?? 0.65))
            sample = SignalSnapshot(audio: SignalSample(value, at: audio.timestamp), tempo: sample.tempo,
                                    decks: sample.decks, event: sample.event)
        }
        let context = FrameContext(signals: sample, params: params, time: time,
                                   beat: input.tempo?.value.beat ?? 0, palette: look.palette,
                                   assets: assets.mapValues(\.texture))
        graph.encode(context: context, into: commands, target: frame.texture)
    }

    private func controlledFlash(_ active: Bool, at now: SignalTime, policy: FlashPolicy) -> Bool {
        defer { previousHigh = active }
        if !active { flashStart = nil; return false }
        if policy == .off { return true }
        if !previousHigh {
            let interval = policy == .strict ? 0.45 : 0.35
            if lastFlash.map({ now.seconds - $0.seconds >= interval }) ?? true {
                flashStart = now
                lastFlash = now
            }
        }
        return flashStart != nil
    }

    private func configureSyphon(_ config: OutputConfiguration, frame: OutputFrame, into buffer: any MTLCommandBuffer) {
        guard config.syphon else { syphon[config.id] = nil; syphonFailures.remove(config.id); return }
        let name = "On One Visuals – \(config.name)"
        if syphon[config.id]?.name != name, !syphonFailures.contains(config.id) {
            syphon[config.id] = SyphonPublisher(name: name, device: device)
            if syphon[config.id] == nil {
                syphonFailures.insert(config.id)
                exchange.health.withLock { $0.error = "Syphon could not start for \(config.name)." }
            }
        }
        syphon[config.id]?.encode(frame, into: buffer)
    }

    private func report(at time: SignalTime, gpu duration: Double, limited: Bool) {
        frames += 1
        gpu += max(0, duration)
        let elapsed = time.seconds - lastReport.seconds
        exchange.health.withLock { health in
            health.lastFrame = time
            health.limiterActive = limited
            if elapsed >= 1 {
                health.framesPerSecond = Int((Double(frames) / elapsed).rounded())
                health.gpuPercent = min(100, Int(gpu / elapsed * 100))
                health.dropped += missed
                if health.framesPerSecond < 54 {
                    if time.seconds - lastReduction.seconds >= 2 {
                        scale = max(0.5, scale - 0.15)
                        lastReduction = time
                    }
                } else {
                    lastReduction = time
                }
                health.scale = scale
            }
        }
        if elapsed >= 1 {
            frames = 0
            missed = 0
            gpu = 0
            lastReport = time
        }
    }
}

extension ParamValue {
    var scalar: Float? {
        if case .scalar(let value) = self { return value }
        return nil
    }
}

struct ModSource: Identifiable {
    let id: String
    let label: String

    static let all = [
        Self(id: "audio.kick", label: "Kick"), Self(id: "audio.sub", label: "Sub"),
        Self(id: "audio.bass", label: "Bass"), Self(id: "audio.mid", label: "Mid"),
        Self(id: "audio.high", label: "High"), Self(id: "audio.energy", label: "Energy"),
        Self(id: "audio.inputEQ", label: "Input EQ"), Self(id: "tempo.beat", label: "Beat sine"),
        Self(id: "deck.crossfader", label: "Crossfader"), Self(id: "deck.mixPosition", label: "Mix position"),
        Self(id: "deck.a.filter", label: "Deck A filter"), Self(id: "deck.b.filter", label: "Deck B filter"),
        Self(id: "constant", label: "Constant"),
    ]

    static func value(_ sourceID: String, in signals: SignalSnapshot) -> Float {
        let audio = signals.audio?.value ?? AudioFeatures()
        let decks = signals.decks?.value ?? DeckState()
        switch sourceID {
        case "audio.kick": return audio.kick
        case "audio.sub": return audio.sub
        case "audio.bass": return audio.bass
        case "audio.mid": return audio.lowMid
        case "audio.high": return audio.hatsAir
        case "audio.energy": return audio.energy
        case "audio.inputEQ": return audio.inputEQ
        case "tempo.beat": return Float(0.5 + 0.5 * sin((signals.tempo?.value.beatPhase ?? 0) * 2 * .pi))
        case "deck.crossfader": return decks.crossfader
        case "deck.mixPosition": return decks.mixPosition
        case "deck.a.filter": return decks.a.filter
        case "deck.b.filter": return decks.b.filter
        case "constant": return 1
        default: return 0
        }
    }
}

/// Stateless preview evaluation until OOMod supplies its envelope engine.
struct SignalModPreview: ModEngine {
    func evaluate(base: [ParamID: ParamValue], slots: [ParamID: [ModSlot]],
                  signals: SignalSnapshot, at time: SignalTime) -> [ParamID: ParamValue] {
        var result = base
        let defaultParams = Dictionary(uniqueKeysWithValues: ShowCatalog.macros.map { ($0.id, $0) })
        for (id, modifiers) in slots {
            let param = defaultParams[id]
            let start = base[id]?.scalar ?? param?.default ?? 0.5
            let depth = modifiers.prefix(Modulation.maxSlotsPerParam).reduce(Float.zero) { total, slot in
                let source = ModSource.value(slot.sourceID, in: signals)
                let shaped: Float
                switch slot.curve {
                case .linear: shaped = source
                case .exponential: shaped = source * source
                case .logarithmic: shaped = sqrt(max(0, source))
                case .sCurve: shaped = source * source * (3 - 2 * source)
                }
                return total + shaped * slot.amount
            }
            result[id] = .scalar(param?.clamped(start + depth) ?? min(1, max(0, start + depth)))
        }
        return result
    }
}
