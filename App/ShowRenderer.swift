import AppKit
import Foundation
import Metal
import OOAssets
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
    /// Moving media; the renderer pulls a frame per tick.
    var players: [AssetID: MediaTexturePlayer] = [:]
    /// 3D models prepared off the render queue.
    var meshes: [AssetID: ObjectMesh] = [:]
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
    /// Latest learned MIDI CC values (0...1), keyed by OOMod source ID `midi.<channel>.<cc>.<device>`.
    let controllers = OSAllocatedUnfairLock(initialState: [String: Float]())
    /// Live values for `{field}` tokens in text layers, such as "artist" and "time".
    let textFields = OSAllocatedUnfairLock(initialState: [String: String]())
    let preview = OutputFrames()
    let program = OutputFrames()

    init(state: RenderState) {
        self.state = OSAllocatedUnfairLock(initialState: state)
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
    // One production graph per picture so each keeps its own trails and exposure.
    private let programGraph: LookGraph
    private let previewGraph: LookGraph
    private let isolatedGraph: LookGraph
    /// Serves Clean outputs: the program look without logos or text, with its own trails.
    private let cleanGraph: LookGraph
    private var cleanSize = CGSize.zero
    private let textLayers: TextLayers?
    // Envelopes and smoothing are per picture, so each one gets its own matrix.
    private let programMod = ModulationMatrix(parameters: ShowCatalog.macros + ShowCatalog.fx)
    private let previewMod = ModulationMatrix(parameters: ShowCatalog.macros + ShowCatalog.fx)
    private let sceneAMod = ModulationMatrix(parameters: ShowCatalog.macros + ShowCatalog.fx)
    private let sceneBMod = ModulationMatrix(parameters: ShowCatalog.macros + ShowCatalog.fx)
    private let cleanMod = ModulationMatrix(parameters: ShowCatalog.macros + ShowCatalog.fx)
    /// Every onset since the last frame, so short hits are not lost between frames.
    private var frameEvents: [SignalSample<SignalEvent>] = []
    private var mediaClocks: [AssetID: MediaPlaybackClock] = [:]
    private var mediaFrames: [AssetID: OutputFrame] = [:]
    private var lastEvents: [SignalEvent.Kind: SignalSample<SignalEvent>] = [:]
    private let basePool: OutputTexturePool
    private let monitorPool: OutputTexturePool
    private let previewPool: OutputTexturePool
    private let modelEmblems: ModelEmblems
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

    /// Frames per second the timer runs at; read and written only on `worker`.
    private var targetRate = 30

    init?(device: any MTLDevice, blitter: OutputBlitter, exchange: RenderExchange, signals: SignalBus,
          recorder: MovieRecorder, frameRate: Int = 30) {
        guard let queue = device.makeCommandQueue(),
              let pipelines = try? RenderPipelines(device: device),
              let programGraph = try? LookGraph(device: device, pipelines: pipelines),
              let previewGraph = try? LookGraph(device: device, pipelines: pipelines),
              let isolatedGraph = try? LookGraph(device: device, pipelines: pipelines),
              let cleanGraph = try? LookGraph(device: device, pipelines: pipelines) else { return nil }
        self.queue = queue
        self.programGraph = programGraph
        self.previewGraph = previewGraph
        self.isolatedGraph = isolatedGraph
        self.cleanGraph = cleanGraph
        cleanGraph.assignment = .clean
        textLayers = TextLayers(device: device)
        self.device = device
        self.blitter = blitter
        self.exchange = exchange
        self.signals = signals
        self.recorder = recorder
        for graph in [programGraph, previewGraph, isolatedGraph, cleanGraph] {
            graph.onProblem = { [exchange] problem in exchange.health.withLock { $0.error = problem } }
        }
        basePool = OutputTexturePool(device: device, capacity: 5)
        monitorPool = OutputTexturePool(device: device)
        previewPool = OutputTexturePool(device: device)
        auxiliaryPool = OutputTexturePool(device: device, capacity: 9)
        modelEmblems = ModelEmblems(device: device)
        timer = DispatchSource.makeTimerSource(queue: worker)
        targetRate = Self.rate(for: frameRate)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / targetRate), leeway: .microseconds(500))
        timer.setEventHandler { @Sendable [weak self] in autoreleasepool { self?.render() } }
        timer.resume()
    }

    /// `requested` is frames per second, or 0 to match the fastest attached display (120 Hz on ProMotion).
    /// Rates that divide the display's refresh (30 or 60 on a 60/120 Hz screen) keep pacing even.
    static func rate(for requested: Int) -> Int {
        let display = min(120, max(60, NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60))
        return requested <= 0 ? display : min(display, max(15, requested))
    }

    /// Changes the render rate between frames.
    func setFrameRate(_ requested: Int) {
        let rate = Self.rate(for: requested)
        worker.async { [self] in
            guard rate != targetRate else { return }
            targetRate = rate
            timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / rate), leeway: .microseconds(500))
        }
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
        frameEvents.removeAll(keepingCapacity: true)
        for kind in SignalEvent.Kind.allCases {
            if let event = signals.latestEvent(kind, previous: lastEvents[kind]),
               event.timestamp != lastEvents[kind]?.timestamp {
                lastEvents[kind] = event
                frameEvents.append(event)
            }
        }
        var assets = mediaAssets(state, at: now)
        assets.merge(modelEmblems.render([state.program, state.preview], meshes: state.meshes, signals: input,
                                         beat: beatPosition(at: now), at: now, into: buffer)) { current, _ in current }
        let target = state.outputs.first(where: { $0.configuration.assignment == .program })?.size
            ?? CGSize(width: 1920, height: 1080)
        let internalSize = CGSize(width: max(64, floor(target.width * CGFloat(scale))),
                                  height: max(64, floor(target.height * CGFloat(scale))))
        if internalSize != graphSize {
            programGraph.resize(to: internalSize, scale: scale)
            isolatedGraph.resize(to: internalSize, scale: scale)
            previewGraph.resize(to: CGSize(width: 640, height: 360), scale: 1)
            graphSize = internalSize
        }
        let limit = state.policy.limitMode
        programGraph.flashLimitMode = limit
        isolatedGraph.flashLimitMode = limit
        cleanGraph.flashLimitMode = limit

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
        let fields = exchange.textFields.withLock { $0 }
        let beat = input.tempo == nil ? now.seconds * 2 : beatPosition(at: now)
        textLayers?.beginFrame(at: now)
        let programOverlays = overlays(for: state.program, role: "program", size: internalSize, assets: assets,
                                       fields: fields, beat: beat, at: now, into: buffer, leases: &leases)
        let previewOverlays = overlays(for: state.preview, role: "preview", size: CGSize(width: 640, height: 360),
                                       assets: assets, fields: fields, beat: beat, at: now, into: buffer,
                                       leases: &leases)
        textLayers?.endFrame()
        encodeLook(state.program, graph: programGraph, mod: programMod, assets: assets, meshes: state.meshes,
                   overlays: programOverlays, at: now, into: raw, commands: buffer,
                   kickBoost: state.cues.kickBoost && panic == 1)
        encodeLook(state.preview, graph: previewGraph, mod: previewMod, assets: assets, meshes: state.meshes,
                   overlays: previewOverlays, at: now, into: preview, commands: buffer)
        let previewShown = preview
        if state.cues.freeze && freeze == nil { freeze = previousBase }
        if !state.cues.freeze { freeze = nil }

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
        let logoAsset = state.program.overlays.first(where: { $0.kind == .emblem })?.assetID.flatMap { assets[$0] }
        let showLogo = flash && state.cues.logo && logoAsset != nil
        blitter.encode(showLogo ? logoAsset?.texture : main.texture, to: program.texture, in: buffer, aspect: .fit,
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
                guard let clean = auxiliaryPool.acquire(width: Int(internalSize.width),
                                                        height: Int(internalSize.height), at: now) else { continue }
                if cleanSize != internalSize {
                    cleanGraph.resize(to: internalSize, scale: scale)
                    cleanSize = internalSize
                }
                encodeLook(state.program, graph: cleanGraph, mod: cleanMod, assets: assets, meshes: state.meshes,
                           at: now, into: clean, commands: buffer)
                source = clean
                leases.append(clean)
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
                    encodeLook(look, graph: isolatedGraph, mod: config.assignment == .sceneB ? sceneBMod : sceneAMod, assets: assets, at: now, into: isolated, commands: buffer)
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
                        self.exchange.preview.submit(previewShown)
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

    /// Stills plus the current frame of each playing video (held when the decoder is behind).
    private func mediaAssets(_ state: RenderState, at now: SignalTime) -> [AssetID: OutputFrame] {
        guard !state.players.isEmpty else {
            if !mediaClocks.isEmpty { mediaClocks.removeAll(); mediaFrames.removeAll() }
            return state.assets
        }
        var assets = state.assets
        let tempo = input.tempo?.value
        let beat = tempo.flatMap { $0.source == .unavailable ? nil : $0.beat }
        for (id, player) in state.players {
            var clock = mediaClocks[id] ?? MediaPlaybackClock(duration: player.duration)
            let position = clock.advance(hostSeconds: now.seconds, beat: beat, bpm: tempo?.bpm ?? 120)
            mediaClocks[id] = clock
            if let frame = player.frame(at: position) {
                mediaFrames[id] = OutputFrame(texture: frame.texture, time: now)
            }
            if let frame = mediaFrames[id] { assets[id] = frame }
        }
        for id in mediaClocks.keys where state.players[id] == nil {
            mediaClocks[id] = nil
            mediaFrames[id] = nil
        }
        return assets
    }

    /// A look's logos (in look order) then its text layers, as frame-graph overlays for a picture of `size`.
    private func overlays(for look: Look, role: String, size: CGSize, assets: [AssetID: OutputFrame],
                          fields: [String: String], beat: Double, at now: SignalTime, into buffer: any MTLCommandBuffer,
                          leases: inout [OutputFrame]) -> LookOverlays {
        let aspect = Float(size.width / max(1, size.height))
        var result: [RenderOverlay] = []
        for overlay in look.overlays where overlay.kind == .emblem {
            let opacity = overlay.params["opacity"]?.scalar ?? 1
            guard opacity > 0, let id = overlay.assetID, let logo = assets[id] else { continue }
            // Size is the fraction of the frame the logo may fill; keep the logo's own shape inside it.
            let fraction = min(1, max(0.02, overlay.params["size"]?.scalar ?? 1.0 / 3.0))
            let relative = Float(logo.texture.width) / Float(max(1, logo.texture.height)) / aspect
            result.append(RenderOverlay(
                texture: logo.texture, placement: .clean,
                center: SIMD2(overlay.params["x"]?.scalar ?? 0.5, overlay.params["y"]?.scalar ?? 0.5),
                size: SIMD2(fraction * min(1, relative), fraction * min(1, 1 / relative)), opacity: opacity))
            leases.append(logo)
        }
        let text = textLayers?.overlays(for: look, role: role, size: size, fields: fields, signals: input,
                                        events: frameEvents, beat: beat, at: now, into: buffer, leases: &leases) ?? []
        let front = text.filter { !$0.behind }.map(\.overlay)
        let behind = text.filter(\.behind).map(\.overlay)
        // "Behind" text goes inside an Object scene, between its backdrop and the model; with no Object
        // scene it is simply drawn before the logos and model emblems.
        let object = ObjectScene.descriptor.id
        if !behind.isEmpty, look.scene.sceneID == object || look.layer?.scene.sceneID == object {
            let layers = behind.map { ObjectScene.Layer(texture: $0.texture, center: $0.center, size: $0.size,
                                                        opacity: $0.opacity) }
            return LookOverlays(overlays: result + front, behindModel: layers)
        }
        return LookOverlays(overlays: behind + result + front)
    }

    /// Tempo arrives at ~30 Hz; carry the beat forward to this frame's time so beat-synced motion is smooth.
    private func beatPosition(at time: SignalTime) -> Double {
        guard let tempo = input.tempo, tempo.value.source != .unavailable, tempo.value.bpm.isFinite,
              tempo.value.bpm > 0 else { return input.tempo?.value.beat ?? 0 }
        let ahead = min(0.25, max(0, time.seconds - tempo.timestamp.seconds))
        return tempo.value.beat + ahead * tempo.value.bpm / 60
    }

    private var controllerValues: [String: Float] { exchange.controllers.withLock { $0 } }

    private func encodeLook(_ look: Look, graph: LookGraph, mod: ModulationMatrix, assets: [AssetID: OutputFrame],
                            meshes: [AssetID: ObjectMesh] = [:], overlays: LookOverlays = LookOverlays(), at time: SignalTime,
                            into frame: OutputFrame, commands: any MTLCommandBuffer, kickBoost: Bool = false) {
        let params = mod.evaluate(base: look.scene.params, slots: look.scene.modSlots.mapValues(ModSourceOption.migrated),
                                  signals: input, controllerValues: controllerValues, events: frameEvents, at: time)
        var sample = input
        if let audio = sample.audio {
            var value = audio.value
            value.kick = kickBoost ? min(1, value.kick * 2) : min(1, value.kick * (params[.react]?.scalar ?? 0.65))
            sample = SignalSnapshot(audio: SignalSample(value, at: audio.timestamp), tempo: sample.tempo,
                                    decks: sample.decks, event: sample.event)
        }
        let context = FrameContext(signals: sample, params: params, time: time,
                                   beat: beatPosition(at: time), palette: look.palette,
                                   assets: assets.mapValues(\.texture))
        graph.encode(look, params: params, context: context, meshes: meshes, overlays: overlays.overlays,
                     behindModel: overlays.behindModel, into: commands, target: frame.texture)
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
                if health.framesPerSecond < targetRate * 9 / 10 {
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

/// A modulation source offered in the UI. IDs are OOMod's `ModSource` IDs.
struct ModSourceOption: Identifiable, Hashable {
    let id: String
    let label: String

    static let all: [Self] = [
        Self(id: "audio.kick", label: "Kick level"), Self(id: "audio.sub", label: "Sub"),
        Self(id: "audio.bass", label: "Bass"), Self(id: "audio.lowMid", label: "Low mid"),
        Self(id: "audio.snareBody", label: "Snare body"), Self(id: "audio.vocal", label: "Vocal"),
        Self(id: "audio.presence", label: "Presence"), Self(id: "audio.hatsAir", label: "Hats / air"),
        Self(id: "audio.energy", label: "Energy"), Self(id: "audio.build", label: "Build"),
        Self(id: "audio.centroid", label: "Brightness (centroid)"), Self(id: "audio.inputEQ", label: "Input EQ"),
        Self(id: "event.kick", label: "Kick hit"), Self(id: "event.snare", label: "Snare hit"),
        Self(id: "event.hat", label: "Hat hit"), Self(id: "event.drop", label: "Drop"),
        Self(id: "event.breakdownStart", label: "Breakdown start"), Self(id: "event.phraseStart", label: "Phrase start"),
        Self(id: "event.trackChanged", label: "Track change"),
        Self(id: "lfo:sine:beats:1.0:0", label: "LFO sine · 1 beat"),
        Self(id: "lfo:sine:beats:4.0:0", label: "LFO sine · 1 bar"),
        Self(id: "lfo:triangle:beats:16.0:0", label: "LFO triangle · 4 bars"),
        Self(id: "lfo:sawUp:beats:32.0:0", label: "LFO saw · 8 bars"),
        Self(id: "lfo:square:beats:0.5:0", label: "LFO square · 1/8"),
        Self(id: "lfo:smoothRandom:beats:4.0:0", label: "Smooth random · 1 bar"),
        Self(id: "deck.crossfader", label: "Crossfader"), Self(id: "deck.mixPosition", label: "Mix position"),
        Self(id: "deck.a.fader", label: "Deck A fader"), Self(id: "deck.b.fader", label: "Deck B fader"),
        Self(id: "deck.a.filter", label: "Deck A filter"), Self(id: "deck.b.filter", label: "Deck B filter"),
        Self(id: "deck.a.eqLow", label: "Deck A low EQ"), Self(id: "deck.b.eqLow", label: "Deck B low EQ"),
        Self(id: "deck.a.jog", label: "Deck A jog spin"), Self(id: "deck.b.jog", label: "Deck B jog spin"),
        Self(id: "deck.c.fader", label: "Deck C fader"), Self(id: "deck.d.fader", label: "Deck D fader"),
        Self(id: "deck.c.filter", label: "Deck C filter"), Self(id: "deck.d.filter", label: "Deck D filter"),
        Self(id: "deck.c.eqLow", label: "Deck C low EQ"), Self(id: "deck.d.eqLow", label: "Deck D low EQ"),
        Self(id: "constant.1.0", label: "Constant"),
    ]

    static func label(for id: String) -> String { all.first { $0.id == id }?.label ?? id }

    /// Source IDs written by the Phase 0 build, mapped to their OOMod equivalents.
    static let legacy: [String: String] = [
        "audio.mid": "audio.lowMid", "audio.high": "audio.hatsAir",
        "tempo.beat": "lfo:sine:beats:1.0:0", "constant": "constant.1.0",
    ]

    static func migrated(_ slots: [ModSlot]) -> [ModSlot] {
        slots.map { slot in
            guard let id = legacy[slot.sourceID] else { return slot }
            var copy = slot
            copy.sourceID = id
            return copy
        }
    }
}
