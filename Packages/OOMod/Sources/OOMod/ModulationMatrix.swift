import Foundation
import OOCore

/// Mutable DSP state for one look and one evaluator (for example, one render thread).
/// Pass immutable controller values and, when available, the lossless event batch for the frame.
public final class ModulationMatrix: ModEngine {
    private struct Envelope {
        var start: Double
        var initial: Float
        var peak: Float
        var attack: Double
        var release: Double

        func value(at now: Double) -> Float {
            let elapsed = max(0, now - start)
            if elapsed < attack {
                return initial + (peak - initial) * Float(elapsed / attack)
            }
            if elapsed == attack { return peak }
            guard release > 0 else { return 0 }
            return peak * Float(max(0, 1 - (elapsed - attack) / release))
        }
    }

    private struct SlotState {
        let config: ModSlot
        let source: ModSource?
        var level: Float = 0
        var previousInput: Float = 0
        var pendingHit: Float?
        var envelope: Envelope?

        init(config: ModSlot) {
            self.config = config
            source = ModSource(id: config.sourceID)
        }
    }

    private let parameters: [ParamID: Param]
    private var states: [ParamID: [SlotState]] = [:]
    private var smoothed: [ParamID: Float] = [:]
    private var eventTimes: [SignalEvent.Kind: SignalTime] = [:]
    private var lastTime: SignalTime?
    private var origin: SignalTime?
    private var lastBeat: Double?

    public init(parameters: [Param] = []) {
        self.parameters = Dictionary(Modulation.macros.map { ($0.id, $0) } + parameters.map { ($0.id, $0) },
                                     uniquingKeysWith: { _, latest in latest })
    }

    public func reset() {
        states.removeAll()
        smoothed.removeAll()
        eventTimes.removeAll()
        lastTime = nil
        origin = nil
        lastBeat = nil
    }

    public func evaluate(base: [ParamID: ParamValue], slots: [ParamID: [ModSlot]],
                         signals: SignalSnapshot, at time: SignalTime) -> [ParamID: ParamValue] {
        evaluate(base: base, slots: slots, signals: signals, controllerValues: [:], at: time)
    }

    public func evaluate(base: [ParamID: ParamValue], slots: [ParamID: [ModSlot]],
                         signals: SignalSnapshot, controllerValues: [String: Float],
                         events: [SignalSample<SignalEvent>] = [],
                         at time: SignalTime) -> [ParamID: ParamValue] {
        if let lastTime, time < lastTime { reset() }
        let now = time.seconds
        let elapsed = now - (origin ?? time).seconds
        let dt = now - (lastTime ?? time).seconds
        origin = origin ?? time
        lastTime = time

        let beat = Self.beatPosition(signals.tempo, at: time)
        let boundary = beat.map { next in
            lastBeat.map { floor($0) != floor(next) } ?? (next == floor(next))
        } ?? false
        lastBeat = beat

        var hits: [SignalEvent.Kind: Float] = [:]
        func consume(_ event: SignalSample<SignalEvent>) {
            let kind = event.value.kind
            guard event.timestamp <= time, eventTimes[kind].map({ $0 < event.timestamp }) ?? true else { return }
            eventTimes[kind] = event.timestamp
            hits[kind] = max(hits[kind] ?? 0, Modulation.unit(event.value.strength))
        }
        for event in events { consume(event) }
        if let event = signals.event { consume(event) }

        let react = Modulation.unit(base[.react]?.scalar ?? parameters[.react]?.default ?? 1)
        let rawDecay = base[.decay]?.scalar ?? parameters[.decay]?.default ?? 1
        let decay = rawDecay.isFinite ? min(2, max(0, rawDecay)) : 1
        var output = base
        var nextStates: [ParamID: [SlotState]] = [:]
        var nextSmoothed: [ParamID: Float] = [:]

        for id in Set(parameters.keys).union(base.keys).union(slots.keys) {
            if let value = base[id], value.scalar == nil { continue }
            let parameter = parameters[id] ?? Param(id: id, name: id.rawValue, default: 0, min: 0, max: 1)
            let rawInitial = base[id]?.scalar ?? parameter.default
            let initial = rawInitial.isFinite ? rawInitial : parameter.default
            let configs = (slots[id] ?? []).prefix(Modulation.maxSlotsPerParam)
            var value = initial
            var updated: [SlotState] = []

            for (index, config) in configs.enumerated() {
                let old = states[id].flatMap { index < $0.count ? $0[index] : nil }
                var state = old.flatMap { $0.config == config ? $0 : nil } ?? SlotState(config: config)
                let source = state.source
                let input = sourceValue(source, base: base, signals: signals, controllerValues: controllerValues,
                                        hits: hits, beat: beat, elapsed: elapsed, now: now)
                let isEvent: Bool
                if case .event = source { isEvent = true } else { isEvent = false }
                let attack = Self.duration(config.attackMS)
                let release = Self.duration(config.releaseMS) * Double(decay)
                let level: Float
                if config.mode == .hit || isEvent {
                    let fired = isEvent ? input > 0 : input >= 0.5 && state.previousInput < 0.5
                    if fired { state.pendingHit = max(state.pendingHit ?? 0, input) }
                    state.previousInput = input
                    if (!config.quantizeToBeat || boundary || beat == nil), let hit = state.pendingHit {
                        state.envelope = Envelope(start: now, initial: state.envelope?.value(at: now) ?? 0,
                                                  peak: hit, attack: attack, release: release)
                        state.pendingHit = nil
                    }
                    level = state.envelope?.value(at: now) ?? 0
                } else {
                    if !config.quantizeToBeat || boundary || beat == nil { state.previousInput = input }
                    state.level = Self.smooth(from: state.level, to: state.previousInput, dt: dt,
                                              duration: state.previousInput > state.level ? attack : release)
                    level = state.level
                }
                let amount = config.amount.isFinite ? min(1, max(-1, config.amount)) : 0
                value += Modulation.shaped(level, curve: config.curve) * amount *
                    (id == .react ? 1 : react) * (parameter.max - parameter.min)
                updated.append(state)
            }

            let target = parameter.clamped(value.isFinite ? value : parameter.default)
            let filtered = Self.smooth(from: smoothed[id] ?? parameter.clamped(initial), to: target,
                                       dt: dt, duration: Double(parameter.smoothing))
            output[id] = .scalar(filtered)
            nextSmoothed[id] = filtered
            if !updated.isEmpty { nextStates[id] = updated }
        }
        states = nextStates
        smoothed = nextSmoothed
        return output
    }

    private func sourceValue(_ source: ModSource?, base: [ParamID: ParamValue], signals: SignalSnapshot,
                             controllerValues: [String: Float], hits: [SignalEvent.Kind: Float],
                             beat: Double?, elapsed: Double, now: Double) -> Float {
        let audio = signals.audio?.value ?? AudioFeatures()
        let decks = signals.decks?.value
        switch source {
        case .band(let band):
            switch band {
            case .sub: return Modulation.unit(audio.sub)
            case .kick: return Modulation.unit(audio.kick)
            case .bass: return Modulation.unit(audio.bass)
            case .lowMid: return Modulation.unit(audio.lowMid)
            case .snareBody: return Modulation.unit(audio.snareBody)
            case .vocal: return Modulation.unit(audio.vocal)
            case .presence: return Modulation.unit(audio.presence)
            case .hatsAir: return Modulation.unit(audio.hatsAir)
            case .inputEQ: return Modulation.unit(audio.inputEQ)
            }
        case .event(let event): return hits[event] ?? 0
        case .centroid: return Modulation.unit(audio.centroid)
        case .energy: return Modulation.unit(audio.energy)
        case .build: return Modulation.unit(audio.build)
        case .crossfader: return Modulation.unit(decks?.crossfader ?? 0)
        case .mixPosition: return Modulation.unit(decks?.mixPosition ?? 0)
        case .deck(let deck, let control):
            guard let decks else { return 0 }
            let channel = decks[deck: deck]
            switch control {
            case .fader: return Modulation.unit(channel.fader)
            // Centred knobs give nothing at 12 o'clock and rise to 1 at either end.
            case .filter: return Modulation.unit(abs(channel.filter - 0.5) * 2)
            case .eqLow: return Modulation.unit(abs(channel.eqLow - 0.5) * 2)
            case .eqMid: return Modulation.unit(abs(channel.eqMid - 0.5) * 2)
            case .eqHigh: return Modulation.unit(abs(channel.eqHigh - 0.5) * 2)
            case .play: return channel.isPlaying ? 1 : 0
            case .jogTouch: return channel.isJogTouched ? 1 : 0
            case .jog: return Modulation.unit(abs(channel.jogSpeed(at: now)))
            }
        case .midiCC, .gameAxis:
            return Modulation.unit(source.flatMap { controllerValues[$0.id] } ?? 0)
        case .constant(let value): return Modulation.unit(value)
        case .macro(let id):
            let parameter = parameters[id]
            let value = base[id]?.scalar ?? parameter?.default ?? 0
            guard let parameter, parameter.max > parameter.min else { return Modulation.unit(value) }
            return Modulation.unit((value - parameter.min) / (parameter.max - parameter.min))
        case .lfo(let lfo): return lfo.value(beat: beat, elapsed: elapsed)
        case nil: return 0
        }
    }

    private static func beatPosition(_ sample: SignalSample<TempoState>?, at time: SignalTime) -> Double? {
        guard let sample, sample.value.source != .unavailable, sample.value.bpm.isFinite,
              sample.value.bpm > 0, sample.value.beat.isFinite else { return nil }
        let beat = sample.value.beat + (time.seconds - sample.timestamp.seconds) * sample.value.bpm / 60
        return beat.isFinite ? beat : nil
    }

    private static func duration(_ ms: Float) -> Double {
        guard ms.isFinite else { return 0 }
        return Double(max(0, ms)) / 1_000
    }

    private static func smooth(from: Float, to: Float, dt: Double, duration: Double) -> Float {
        guard duration.isFinite, duration > 0 else { return to }
        return from + (to - from) * Float(-expm1(-dt / duration))
    }
}

private extension ParamValue {
    var scalar: Float? {
        if case .scalar(let value) = self { return value }
        return nil
    }
}
