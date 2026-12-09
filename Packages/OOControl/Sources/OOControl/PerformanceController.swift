import Foundation
import OOCore
import OOMod
import OOSerato

/// Operator state has one serialized owner. Publish value snapshots to rendering and deliver
/// device callbacks to the owner from the app's input queue.
public final class PerformanceController {
    public struct Cue: Equatable, Sendable {
        public var look: Look
        public var presetID: UUID?
        public var slot: Int?
        fileprivate var baseline: Look

        public init(look: Look, presetID: UUID? = nil, slot: Int? = nil) {
            self.look = look
            self.presetID = presetID
            self.slot = slot
            baseline = look
        }
    }

    private struct State: Equatable {
        var program: Cue
        var alternate: Cue
        var preview: Cue
    }

    public enum Output: Equatable, Sendable {
        case action(Action)
        case signal(SignalSample<SignalEvent>)
    }

    public var library: PresetLibrary
    public var banks: PresetBanks
    public var locks = LookLocks()
    public var rules = TrackRules()
    public var autoPilot = AutoPilot()
    public var showEvents = ShowEvents()
    public var randomizer: LookRandomizer
    public var morphSeconds: Double = 0
    public var liveEdit = false
    public var dropPresetID: UUID?
    public var onOutput: ((Output) -> Void)?

    public private(set) var currentBank = 1
    public private(set) var morph: LookMorph?
    public private(set) var currentTrack: SeratoTrack?
    public var program: Cue { state.program }
    public var alternate: Cue { state.alternate }
    public var preview: Cue { state.preview }
    public var undoCount: Int { history.count }
    public var queuedSlot: Int? { preview.look == program.look ? nil : preview.slot }
    public var isDirty: Bool {
        let cue = liveEdit ? program : preview
        return cue.presetID.map { library.isDirty(cue.look, comparedTo: $0) } ?? (cue.look != cue.baseline)
    }

    private var state: State
    private var history: [State] = []
    private var recentEvents: [SignalEvent.Kind: SignalTime] = [:]
    private var parameterEdit: (id: ParamID, time: SignalTime, live: Bool)?
    private var random = SystemRandomNumberGenerator()

    public init(initial: Look, alternate: Look? = nil, library: PresetLibrary = .init(),
                banks: PresetBanks = .init(), scenes: [SceneDescriptor] = [], palettes: [[PaletteColor]] = []) {
        state = State(program: Cue(look: initial), alternate: Cue(look: alternate ?? initial), preview: Cue(look: initial))
        self.library = library
        self.banks = banks
        randomizer = LookRandomizer(scenes: scenes, palettes: palettes)
    }

    public func selectBank(_ bank: Int) {
        if (1...PresetBank.count).contains(bank) { currentBank = bank }
    }

    public func programLook(at time: SignalTime) -> Look {
        var look = morph?.look(at: time) ?? program.look
        if showEvents.frame(at: time).kickBoost { look.scene.params[.react] = .scalar(1) }
        return look
    }

    public func loadSlot(_ slot: Int, at time: SignalTime) {
        guard let id = banks[slot: slot] else { return }
        loadPreset(id, toProgram: liveEdit, slot: slot, at: time)
    }

    public func loadPreset(_ id: UUID, toProgram: Bool, slot: Int? = nil, at time: SignalTime) {
        guard let entry = library[id] else { return }
        var next = state
        let current = toProgram ? program : preview
        let cue = makeCue(entry.preset, preserving: current.look, slot: slot)
        if toProgram { next.program = cue } else { next.preview = cue }
        commit(next, at: time, animated: toProgram)
    }

    public func editLook(_ look: Look, at time: SignalTime) {
        var next = state
        if liveEdit { next.program.look = look } else { next.preview.look = look }
        commit(next, at: time)
    }

    public func setParameter(_ id: ParamID, value: Float, at time: SignalTime) {
        guard value.isFinite else { return }
        var next = state
        if liveEdit { next.program.look.scene.params[id] = .scalar(value) }
        else { next.preview.look.scene.params[id] = .scalar(value) }
        guard next != state else { return }
        let coalesce = parameterEdit.map {
            $0.id == id && $0.live == liveEdit && time >= $0.time && time.nanoseconds - $0.time.nanoseconds <= 250_000_000
        } ?? false
        commit(next, at: time, recordHistory: !coalesce)
        parameterEdit = (id, time, liveEdit)
    }

    public func editAlternate(_ look: Look, at time: SignalTime) {
        var next = state
        next.alternate.look = look
        commit(next, at: time)
    }

    public func revert(at time: SignalTime) {
        let cue = liveEdit ? program : preview
        if let id = cue.presetID {
            loadPreset(id, toProgram: liveEdit, slot: cue.slot, at: time)
        } else {
            editLook(locks.apply(to: cue.baseline, preserving: cue.look), at: time)
        }
    }

    @discardableResult
    public func updatePreset(captureThumbnail: ((Look) throws -> AssetID)? = nil) throws -> PresetEntry {
        let cue = liveEdit ? program : preview
        guard let id = cue.presetID, var preset = library[id]?.preset else { throw PresetLibrary.Failure.missingPreset }
        preset.look = cue.look
        let updated = try library.update(preset, captureThumbnail: captureThumbnail)
        if liveEdit { state.program.baseline = cue.look } else { state.preview.baseline = cue.look }
        return updated
    }

    @discardableResult
    public func tagCurrentTrack(with id: UUID? = nil) -> Bool {
        guard let currentTrack, let id = id ?? program.presetID, library[id] != nil else { return false }
        return rules.tag(currentTrack, with: id)
    }

    public func dispatch(_ action: Action, phase: ActionPhase = .triggered, at time: SignalTime) {
        // A label-only action never needs release handling.
        let showEvent = showEvents.handle(action, phase: phase, at: time)
        guard phase != .released else { return }
        switch action {
        case .pad(let pad):
            if let slot = PresetBanks.slot(bank: currentBank, pad: pad) { loadSlot(slot, at: time) }
        case .takePreview:
            var next = state
            next.program = preview
            next.program.look = locks.apply(to: preview.look, preserving: program.look)
            commit(next, at: time, animated: true)
        case .swapAB:
            var next = state
            next.program = alternate
            next.alternate = program
            commit(next, at: time)
        case .undoLook:
            parameterEdit = nil
            if let previous = history.popLast() {
                if previous.program != program { morph = nil }
                state = previous
            }
        case .previousScene: stepScene(by: -1, at: time)
        case .nextScene: stepScene(by: 1, at: time)
        case .nextLook: stepLook(by: 1, at: time)
        case .previousLook: stepLook(by: -1, at: time)
        case .shuffle: randomize(.shuffle, at: time)
        case .rollScene: randomize(.scene, at: time)
        case .rollLook: randomize(.look, at: time)
        case .drop:
            if let id = dropPresetID { loadPreset(id, toProgram: true, at: time) }
            else { autoPilot.receive(.drop, at: time) }
            onOutput?(.signal(SignalSample(SignalEvent(.drop), at: time)))
            recentEvents[.drop] = time
        case .panic:
            var next = state
            let preset = program.presetID.flatMap { library[$0]?.preset.look } ?? program.baseline
            next.program.look = locks.apply(to: preset, preserving: program.look)
            next.program.look.effects = preset.effects
            autoPilot.cancelQueued()
            morph = nil
            commit(next, at: time)
        default:
            if !showEvent { onOutput?(.action(action)) }
        }
    }

    public func receive(_ event: SignalSample<SignalEvent>, track: SeratoTrack? = nil,
                        crate: String? = nil, playlist: String? = nil) {
        let kind = event.value.kind
        guard recentEvents[kind].map({ $0 < event.timestamp }) ?? true else { return }
        recentEvents[kind] = event.timestamp
        if kind == .trackChanged {
            currentTrack = track
            if applyRules(to: track, crate: crate, playlist: playlist, at: event.timestamp) { return }
        }
        autoPilot.receive(kind, at: event.timestamp)
    }

    /// Call from the Serato bridge's trackChanged callback, which provides the latest history
    /// track even when no physical controller is connected.
    public func receiveTrackChange(deck: DeckID?, track: SeratoTrack?, at time: SignalTime,
                                   crate: String? = nil, playlist: String? = nil) {
        receive(.init(SignalEvent(.trackChanged, deck: deck), at: time), track: track, crate: crate, playlist: playlist)
    }

    /// W2 publishes a trackChanged event after the live-deck hold. If the event carries no deck,
    /// pass the latest history track explicitly using the overload above.
    public func receive(_ event: SignalSample<SignalEvent>, from bridge: any SeratoBridge) {
        let track = event.value.kind == .trackChanged ? event.value.deck.flatMap { bridge.nowPlaying(on: $0) } : nil
        receive(event, track: track)
    }

    public func tick(at time: SignalTime, signals: SignalSnapshot) {
        if let morph, morph.progress(at: time) == 1 { self.morph = nil }
        if let event = signals.event, event.timestamp <= time, event.value.kind != .trackChanged {
            receive(event)
        }
        let tempo = signals.tempo?.value
        let bar = tempo.flatMap { $0.source == .unavailable ? nil : $0.bar }
        let phase = tempo.map { $0.barPhase }
        guard autoPilot.tick(at: time, bar: bar, barPhase: phase) else { return }
        if autoPilot.pool == .shuffleScenes {
            if let scene = autoPilot.chooseScene(randomizer.scenes, current: program.look.scene.sceneID, using: &random) {
                var chooser = randomizer
                chooser.scenes = [scene]
                let rolled = chooser.randomized(program.look, kind: .shuffle, using: &random)
                var next = state
                next.program = Cue(look: locks.apply(to: rolled, preserving: program.look))
                commit(next, at: time, animated: true)
            }
        } else if let id = autoPilot.choosePreset(library: library, banks: banks, current: program.presetID,
                                                  audio: signals.audio?.value, using: &random) {
            let slot = banks.slots.firstIndex(of: id).map { $0 + 1 }
            loadPreset(id, toProgram: true, slot: slot, at: time)
        }
    }

    private func applyRules(to track: SeratoTrack?, crate: String?, playlist: String?, at time: SignalTime) -> Bool {
        var next = state
        var loaded = false
        var canvasSource: AssetID?
        for result in rules.evaluate(track, crate: crate, playlist: playlist) {
            let preset: Preset?
            switch result {
            case .loadPreset(let id): preset = library[id]?.preset
            case .loadTaggedPreset(let tag): preset = library.search(tag: tag).first?.preset
            case .setPool(let pool):
                autoPilot.pool = pool
                continue
            case .setCanvasSource(let id):
                canvasSource = id
                continue
            }
            if let preset {
                next.program = makeCue(preset, preserving: program.look,
                                       slot: banks.slots.firstIndex(of: preset.id).map { $0 + 1 })
                loaded = true
            }
        }
        if let canvasSource { next.program.look.scene.assets["source"] = canvasSource }
        next.program.look = locks.apply(to: next.program.look, preserving: program.look)
        commit(next, at: time, animated: loaded)
        return loaded
    }

    private func makeCue(_ preset: Preset, preserving look: Look, slot: Int?) -> Cue {
        var cue = Cue(look: preset.look, presetID: preset.id, slot: slot)
        cue.look = locks.apply(to: preset.look, preserving: look)
        return cue
    }

    private func randomize(_ kind: LookRandomizer.Kind, at time: SignalTime) {
        let current = liveEdit ? program.look : preview.look
        let rolled = randomizer.randomized(current, kind: kind, using: &random)
        editLook(locks.apply(to: rolled, preserving: current), at: time)
    }

    private func stepScene(by step: Int, at time: SignalTime) {
        let scenes = randomizer.scenes
        let current = liveEdit ? program.look : preview.look
        guard !scenes.isEmpty else { return }
        let index = scenes.firstIndex { $0.id == current.scene.sceneID }
            ?? (step > 0 ? scenes.count - 1 : 0)
        let scene = scenes[(index + step + scenes.count) % scenes.count]
        guard scene.id != current.scene.sceneID else { return }
        let chooser = LookRandomizer(scenes: [scene], palettes: [])
        let replacement = chooser.randomized(current, kind: .shuffle, using: &random)
        editLook(locks.apply(to: replacement, preserving: current), at: time)
    }

    private func stepLook(by step: Int, at time: SignalTime) {
        let slots = (1...PresetBank.padsPerBank).compactMap { PresetBanks.slot(bank: currentBank, pad: $0) }
            .filter { banks[slot: $0].flatMap { library[$0] } != nil }
        guard !slots.isEmpty else { return }
        let currentSlot = liveEdit ? program.slot : preview.slot
        let index = currentSlot.flatMap { slots.firstIndex(of: $0) } ?? (step > 0 ? slots.count - 1 : 0)
        loadSlot(slots[(index + step + slots.count) % slots.count], at: time)
    }

    private func commit(_ next: State, at time: SignalTime, animated: Bool = false, recordHistory: Bool = true) {
        guard next != state else { return }
        parameterEdit = nil
        if next.program.look != program.look {
            let current = morph?.look(at: time) ?? program.look
            let descriptors = randomizer.scenes.flatMap(\.params)
            let transition = LookMorph(from: current, to: next.program.look, startedAt: time,
                                       duration: animated ? morphSeconds : 0, parameters: descriptors + Modulation.macros)
            morph = transition.duration > 0 ? transition : nil
        }
        if recordHistory {
            history.append(state)
            if history.count > 20 { history.removeFirst() }
        }
        state = next
    }
}
