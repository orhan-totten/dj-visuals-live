import OOCore
import OOMod

public struct MIDIInputRouter: Sendable {
    public enum LearnInput: Equatable, Sendable {
        case automatic, absoluteCC(MIDITakeover), relativeCC(MIDIRelativeEncoding)
        case cc14(MIDITakeover), nrpn(MIDITakeover), pitchBend(MIDITakeover)
    }

    public struct LearnRequest: Equatable, Sendable {
        public let target: ControlTarget
        public let input: LearnInput
        public let activation: MIDIBinding.Activation
        public let device: String?

        public init(target: ControlTarget, input: LearnInput = .automatic,
                    activation: MIDIBinding.Activation = .momentary, device: String? = nil) {
            self.target = target
            self.input = input
            self.activation = activation
            self.device = device
        }
    }

    public enum ProgramNumbering: Sendable {
        /// Programs 1–127 address the matching display slot, and program 0 addresses slot 128.
        case matchingDisplay, zeroBased
    }

    private struct TakeoverState: Sendable {
        var previous: Float?
        var output: Float?
        var anchor: Float?
        var position: Float?
    }

    private struct Device: Sendable {
        var decoder = MIDIStreamDecoder()
        var mapping: MIDIMapping?
        var takeover: [MIDISource: TakeoverState] = [:]
        var held: [MIDISource: ControlTarget] = [:]
        var down: Set<MIDISource> = []
        var modulation: [String: Float] = [:]
    }

    public var programChannel: UInt8? = 0
    public var programNumbering: ProgramNumbering = .matchingDisplay
    public var learning: LearnRequest?
    public private(set) var lastLearned: MIDIBinding?
    private var devices: [String: Device] = [:]

    public init() {}

    public var modulationValues: [String: Float] {
        devices.values.reduce(into: [:]) { result, device in result.merge(device.modulation) { _, latest in latest } }
    }

    public func mapping(for device: String) -> MIDIMapping? { devices[device]?.mapping }

    @discardableResult
    public mutating func setMapping(_ mapping: MIDIMapping?, for device: String) -> [ControlCommand] {
        let releases = releaseDevice(device)
        devices[device, default: Device()].mapping = mapping
        return releases
    }

    /// Drop endpoint state and send releases while keeping its saved mapping for reconnects.
    public mutating func releaseDevice(_ device: String) -> [ControlCommand] {
        guard let previous = devices[device] else { return [] }
        devices[device] = Device(mapping: previous.mapping)
        return previous.held.values.compactMap { ControlCommand.activation($0, phase: .released) }
    }

    public mutating func receive(_ bytes: some Sequence<UInt8>, from device: String,
                                 current: (ParamID) -> Float) -> [ControlCommand] {
        var state = devices.removeValue(forKey: device) ?? Device()
        defer { devices[device] = state }
        let messages = state.decoder.decode(bytes)
        var commands: [ControlCommand] = []
        for message in messages {
            let (source, raw, maxValue) = Self.components(message)
            let position = Float(raw) / Float(maxValue)
            if case .cc(let channel, let number) = source {
                let id = ModSource.midiCC(device: device, channel: channel, controller: number).id
                state.modulation[id] = position
            }

            if let request = learning, request.device == nil || request.device == device,
               let binding = Self.learn(request, source: source, raw: raw, maximum: maxValue) {
                if let prior = state.held.removeValue(forKey: source),
                   let release = ControlCommand.activation(prior, phase: .released) { commands.append(release) }
                state.down.remove(source)
                state.takeover[source] = nil
                var mapping = state.mapping ?? MIDIMapping(name: device)
                mapping.bind(binding)
                state.mapping = mapping
                lastLearned = binding
                learning = nil
                continue
            }

            guard let binding = state.mapping?.bindings.first(where: { $0.source == source }) else {
                if case .program(let channel, let number) = source, channel == programChannel {
                    let slot = programNumbering == .matchingDisplay ? (number == 0 ? 128 : Int(number)) : Int(number) + 1
                    commands.append(.presetSlot(slot))
                }
                continue
            }

            if case .parameter(let id) = binding.target {
                // Several messages in one packet can target the same parameter.
                let lastValue = commands.reversed().compactMap { command -> Float? in
                    if case .parameter(let target, let value) = command, target == id { return value }
                    return nil
                }.first
                let actual = Self.unit(lastValue ?? current(id))
                var takeover = state.takeover[source] ?? TakeoverState()
                let value: Float?
                switch binding.input {
                case .relative(let encoding):
                    let delta = encoding.delta(UInt8(truncatingIfNeeded: raw))
                    value = delta == 0 ? nil : Self.unit(actual + Float(delta) / 127)
                case .absolute(let mode):
                    value = Self.absolute(position, actual: actual, mode: mode, state: &takeover)
                }
                state.takeover[source] = takeover
                if let value { commands.append(.parameter(id, value)) }
            } else if case .program = source {
                if let trigger = ControlCommand.activation(binding.target, phase: .triggered) { commands.append(trigger) }
            } else {
                let down = Self.isDown(source, raw: raw, maximum: maxValue)
                if down, state.down.insert(source).inserted {
                    let phase: ActionPhase = binding.activation == .latch ? .triggered : .pressed
                    if let trigger = ControlCommand.activation(binding.target, phase: phase) { commands.append(trigger) }
                    if phase == .pressed { state.held[source] = binding.target }
                } else if !down, state.down.remove(source) != nil, let target = state.held.removeValue(forKey: source),
                          let release = ControlCommand.activation(target, phase: .released) {
                    commands.append(release)
                }
            }
        }
        return commands
    }

    private static func learn(_ request: LearnRequest, source: MIDISource, raw: UInt16, maximum: UInt16) -> MIDIBinding? {
        let input: MIDIBinding.Input
        if case .parameter = request.target {
            switch (request.input, source) {
            case (.automatic, .cc), (.automatic, .pitchBend), (.automatic, .note):
                if case .note = source, raw == 0 { return nil }
                input = .absolute(.jump)
            case (.absoluteCC(let takeover), .cc), (.cc14(let takeover), .cc14),
                 (.nrpn(let takeover), .nrpn), (.pitchBend(let takeover), .pitchBend):
                input = .absolute(takeover)
            case (.relativeCC(let encoding), .cc):
                guard encoding.delta(UInt8(truncatingIfNeeded: raw)) != 0 else { return nil }
                input = .relative(encoding)
            default: return nil
            }
        } else {
            switch source {
            case .note, .cc, .program:
                guard isDown(source, raw: raw, maximum: maximum) else { return nil }
                input = .absolute(.jump)
            default: return nil
            }
        }
        return MIDIBinding(source: source, target: request.target, input: input, activation: request.activation)
    }

    private static func components(_ message: MIDIMessage) -> (MIDISource, UInt16, UInt16) {
        switch message {
        case .cc(let ch, let n, let v): (.cc(channel: ch, number: n), UInt16(v), 127)
        case .cc14(let ch, let n, let v): (.cc14(channel: ch, number: n), v, 16_383)
        case .nrpn(let ch, let n, let v): (.nrpn(channel: ch, number: n), v, 16_383)
        case .note(let ch, let n, let v): (.note(channel: ch, number: n), UInt16(v), 127)
        case .program(let ch, let n): (.program(channel: ch, number: n), 127, 127)
        case .pitchBend(let ch, let v): (.pitchBend(channel: ch), v, 16_383)
        }
    }

    private static func isDown(_ source: MIDISource, raw: UInt16, maximum: UInt16) -> Bool {
        switch source {
        case .note: return raw > 0
        case .program: return true
        default: return raw > (maximum + 1) / 2
        }
    }

    private static func absolute(_ value: Float, actual: Float, mode: MIDITakeover, state: inout TakeoverState) -> Float? {
        defer { state.previous = value }
        if let output = state.output, abs(output - actual) > 0.0001 {
            state = TakeoverState()
        }
        let output: Float
        switch mode {
        case .jump: output = value
        case .pickup:
            if state.output == nil {
                let crossed = state.previous.map { ($0 - actual) * (value - actual) <= 0 } ?? false
                guard crossed || abs(value - actual) <= 1.0 / 127 else { return nil }
            }
            output = value
        case .scale:
            let anchor = state.anchor ?? actual
            let position = state.position ?? value
            state.anchor = anchor
            state.position = position
            if value < position, position > 0 { output = anchor * value / position }
            else if value > position, position < 1 { output = anchor + (1 - anchor) * (value - position) / (1 - position) }
            else { output = anchor }
        }
        state.output = output
        return output
    }

    private static func unit(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }
}
