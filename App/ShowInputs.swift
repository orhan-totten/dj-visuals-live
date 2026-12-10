import AppKit
import CoreMIDI
import Foundation
import OOAudio
import OOControl
import OOCore
import OOSerato
import OOSim
import OOTempo
import os

final class SimulatorClock: TempoClock, Sendable {
    private struct Timing {
        var origin: SignalTime = .now
        var lastTap: SignalTime?
        var bpm: Double = 120
        var source = TempoState.Source.auto
        var phraseLength = 8
        var offset = 0.0
    }

    private let timing = OSAllocatedUnfairLock(initialState: Timing())

    func configure(phraseLength: Int, offset: Double) {
        timing.withLock {
            $0.phraseLength = max(1, phraseLength)
            $0.offset = offset / 1_000
        }
    }

    func sample(at time: SignalTime) -> SignalSample<TempoState> {
        let current = timing.withLock { $0 }
        let seconds = max(0, time.seconds - current.origin.seconds + current.offset)
        let beat = seconds * current.bpm / 60
        let beatsPerBar = Double(TempoGrid.beatsPerBar)
        let totalBars = Int(beat / beatsPerBar)
        var state = TempoState()
        state.source = current.source
        state.bpm = current.bpm
        state.beat = beat
        state.beatPhase = beat.truncatingRemainder(dividingBy: 1)
        state.barPhase = (beat / beatsPerBar).truncatingRemainder(dividingBy: 1)
        state.bar = totalBars + 1
        state.phrase = totalBars / current.phraseLength + 1
        return SignalSample(state, at: time)
    }

    func tap(at time: SignalTime) {
        timing.withLock {
            if let previous = $0.lastTap {
                let interval = time.seconds - previous.seconds
                if (0.2...2.0).contains(interval) {
                    $0.bpm = 60 / interval
                    $0.source = .tap
                    $0.origin = time
                }
            }
            $0.lastTap = time
        }
    }

    func resetDownbeat(at time: SignalTime) { timing.withLock { $0.origin = time } }
}

final class SimulatorInput: Sendable {
    static let source = AudioInput(id: "simulator", name: "Simulator", kind: .device)
    static let none = AudioInput(id: "off", name: "No input", kind: .device)

    private struct Config {
        /// The simulator is the selected source: publish its pulse and its tempo.
        var enabled = true
        /// "No input" is selected: publish silence so meters and scenes settle. When a real
        /// input is selected neither flag is set and the simulator publishes nothing at all.
        var silent = false
        var gain: Float = 1
        var autoGain = false
    }

    private let config = OSAllocatedUnfairLock(initialState: Config())
    private let timer: DispatchSourceTimer

    init(signals: SignalBus, clock: SimulatorClock) {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.onone.visuals.simulator"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        let pulse = PulseSimulator()
        timer.setEventHandler { @Sendable [config] in
            let now = SignalTime.now
            let config = config.withLock { $0 }
            guard config.enabled || config.silent else { return }
            if config.enabled { signals.publish(tempo: clock.sample(at: now)) }
            var audio = AudioFeatures()
            if config.enabled {
                let kick = pulse.sample(at: now).value.kick
                let gain = config.autoGain ? 1 : config.gain
                audio.kick = min(1, kick * gain)
                audio.sub = audio.kick * 0.82
                audio.bass = audio.kick * 0.68
                audio.lowMid = audio.kick * 0.4
                audio.hatsAir = (1 - audio.kick) * 0.45
                audio.rms = audio.kick * 0.32
                audio.peak = audio.kick * 0.65
                audio.energy = audio.kick * 0.6
                audio.isSilent = false
            }
            signals.publish(audio: SignalSample(audio, at: now))
        }
        self.timer = timer
        timer.resume()
    }

    func configure(enabled: Bool, silent: Bool = false, gain: Float, autoGain: Bool) {
        config.withLock { $0 = Config(enabled: enabled, silent: silent, gain: gain, autoGain: autoGain) }
    }

    deinit { timer.cancel() }
}

struct MIDIAddress: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case cc, note, pitch, nrpn, program
    }

    var device: Int32
    var channel: UInt8
    var kind: Kind
    var number: UInt16

    var label: String {
        let channel = Int(channel) + 1
        return switch kind {
        case .cc: "CC \(number) · Ch \(channel)"
        case .note: "Note \(number) · Ch \(channel)"
        case .pitch: "Pitch · Ch \(channel)"
        case .nrpn: "NRPN \(number) · Ch \(channel)"
        case .program: "PC \(number) · Ch \(channel)"
        }
    }
}

struct MIDIMessage: Sendable {
    let address: MIDIAddress
    let value: UInt16

    var normalized: Float {
        Float(value) / (address.kind == .pitch || address.kind == .nrpn ? 16_383 : 127)
    }

    var bytes: [UInt8] {
        let channel = address.channel
        let number = UInt8(clamping: address.number)
        let value = UInt8(clamping: value)
        return switch address.kind {
        case .cc: [0xB0 | channel, number, value]
        case .note: [0x90 | channel, number, value]
        case .program: [0xC0 | channel, number]
        case .pitch: [0xE0 | channel, UInt8(self.value & 127), UInt8(self.value >> 7)]
        case .nrpn: []
        }
    }
}

enum MIDITarget: Codable, Equatable, Sendable {
    case action(Action)
    case parameter(ParamID)
}

struct MIDIBinding: Codable, Equatable, Identifiable, Sendable {
    enum Takeover: String, Codable, CaseIterable, Sendable { case jump, pickup, scale, relative }

    var id = UUID()
    var address: MIDIAddress
    var target: MIDITarget
    var takeover = Takeover.jump
    /// The knob's or fader's middle (12 o'clock) is the setting's default; left goes down to its minimum and
    /// right up to its maximum. On by default for controls learned while a Denon MC7000 is connected.
    var centred = false
}

extension MIDIBinding {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        address = try values.decode(MIDIAddress.self, forKey: .address)
        target = try values.decode(MIDITarget.self, forKey: .target)
        takeover = try values.decodeIfPresent(Takeover.self, forKey: .takeover) ?? .jump
        centred = try values.decodeIfPresent(Bool.self, forKey: .centred) ?? false
    }

    /// Where a control at `position` (0…1) puts a setting, in the setting's own units.
    func value(at position: Float, min: Float, max: Float, default neutral: Float) -> Float {
        guard centred else { return min + (max - min) * position }
        let dead: Float = 1.5 / 127
        if abs(position - 0.5) <= dead { return neutral }
        if position < 0.5 { return neutral - (neutral - min) * (0.5 - dead - position) / (0.5 - dead) }
        return neutral + (max - neutral) * (position - 0.5 - dead) / (0.5 - dead)
    }
}

struct LearnedController: Codable, Equatable, Sendable {
    struct Binding: Codable, Equatable, Sendable {
        var address: MIDIAddress
        var start: Float = 0
        var end: Float = 1

        func position(for signal: MIDIMessage) -> Float {
            guard abs(end - start) > 0.05 else { return signal.normalized }
            return min(1, max(0, (signal.normalized - start) / (end - start)))
        }
    }

    var crossfader: Binding?
    var deckA: Binding?
    var deckB: Binding?
}

final class MIDIInput {
    private struct Batch {
        let device: Int32
        var messages: [MIDIMessage] = []
    }

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connections = Set<MIDIEndpointRef>()

    init(onMessage: @escaping @Sendable (MIDIMessage) -> Void, onDevicesChanged: @escaping @Sendable () -> Void) {
        let changed: MIDINotifyBlock = { @Sendable _ in onDevicesChanged() }
        guard MIDIClientCreateWithBlock("On One Visuals" as CFString, &client, changed) == noErr else { return }
        let receive: MIDIReceiveBlock = { @Sendable list, sender in
            let device = Int32(truncatingIfNeeded: UInt(bitPattern: sender))
            var batch = Batch(device: device)
            withUnsafeMutablePointer(to: &batch) {
                MIDIEventListForEachEvent(list, MIDIInput.midiEventVisitor, $0)
            }
            for message in batch.messages { onMessage(message) }
        }
        if MIDIInputPortCreateWithProtocol(client, "On One Input" as CFString, ._1_0, &port, receive) == noErr {
            refreshSources()
        }
    }

    /// Display names of the connected MIDI sources, for matching controller profiles.
    static func sourceNames() -> [String] {
        (0..<MIDIGetNumberOfSources()).compactMap { index in
            let source = MIDIGetSource(index)
            guard source != 0 else { return nil }
            var name: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name) == noErr,
                  let value = name?.takeRetainedValue() else { return nil }
            return value as String
        }
    }

    func refreshSources() {
        guard port != 0 else { return }
        let sources = Set((0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter { $0 != 0 })
        for source in connections.subtracting(sources) { MIDIPortDisconnectSource(port, source) }
        connections.formIntersection(sources)
        for source in sources.subtracting(connections) {
            var id = Int32(bitPattern: source)
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id)
            let sender = UnsafeMutableRawPointer(bitPattern: UInt(UInt32(bitPattern: id)))
            if MIDIPortConnectSource(port, source, sender) == noErr { connections.insert(source) }
        }
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }

    private static func parse(_ message: MIDIUniversalMessage, device: Int32) -> MIDIMessage? {
        guard message.type == .channelVoice1 else { return nil }
        let voice = message.channelVoice1
        let kind: MIDIAddress.Kind
        let number: UInt16
        let value: UInt16
        switch voice.status {
        case .noteOn, .noteOff:
            kind = .note
            number = UInt16(voice.note.number)
            value = voice.status == .noteOff ? 0 : UInt16(voice.note.velocity)
        case .controlChange:
            kind = .cc
            number = UInt16(voice.controlChange.index)
            value = UInt16(voice.controlChange.data)
        case .pitchBend:
            kind = .pitch
            number = 0
            value = voice.pitchBend
        case .programChange:
            kind = .program
            number = UInt16(voice.program)
            value = 127
        default:
            return nil
        }
        return MIDIMessage(address: MIDIAddress(device: device, channel: voice.channel, kind: kind, number: number),
                           value: value)
    }

    private static let midiEventVisitor: MIDIEventVisitor = { context, _, message in
        guard let batch = context?.assumingMemoryBound(to: Batch.self),
              let event = parse(message, device: batch.pointee.device) else { return }
        batch.pointee.messages.append(event)
    }
}
