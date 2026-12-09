import OOCore

public struct ControllerLearn: Sendable {
    public enum LearnError: Error { case noInput, insufficientRange, duplicateAddress, unfinished }

    public struct Step: Equatable, Sendable {
        public let target: ControllerTarget
        public let instruction: String
    }

    public static let steps: [Step] = {
        var steps = [Step(target: ControllerTarget(.crossfader),
                          instruction: "Move the crossfader fully left, then fully right.")]
        for deck in [DeckID.a, .b] {
            let name = deck == .a ? "Deck 1" : "Deck 2"
            for (control, instruction) in [
                (ControllerControl.channelFader, "Move the channel fader fully down, then fully up."),
                (.play, "Press Play."), (.eqLow, "Turn low EQ from minimum to maximum."),
                (.eqMid, "Turn mid EQ from minimum to maximum."), (.eqHigh, "Turn high EQ from minimum to maximum."),
                (.filter, "Turn the filter from minimum to maximum."), (.loadTrack, "Press Load."),
                (.jogTouch, "Touch the jog wheel."), (.pitch, "Move pitch from slowest to fastest."),
            ] {
                steps.append(Step(target: ControllerTarget(control, deck: deck), instruction: "\(name) · \(instruction)"))
            }
            for pad in 1...8 {
                steps.append(Step(target: ControllerTarget(.pad, deck: deck, pad: pad), instruction: "\(name) · Press pad \(pad)."))
            }
        }
        return steps
    }()

    public private(set) var index = 0
    public private(set) var bindings: [ControllerBinding] = []
    private var captured: [ControllerMIDIMessage.Address: RangeCapture] = [:]

    public init() {}

    public var currentStep: Step? { Self.steps.indices.contains(index) ? Self.steps[index] : nil }

    public mutating func observe(_ message: ControllerMIDIMessage) {
        guard let step = currentStep else { return }
        let kind = message.address.kind
        if step.target.control.isContinuous {
            guard kind == .cc || kind == .pitchBend else { return }
        } else {
            guard (kind == .note && message.value > 0) || (kind == .cc && message.value >= 64) else { return }
        }
        captured[message.address, default: RangeCapture(first: message.value)].add(message.value)
    }

    public mutating func finishStep() throws {
        guard let target = currentStep?.target else { return }
        guard !captured.isEmpty else { throw LearnError.noInput }

        let continuous = target.control.isContinuous
        let candidates = captured.filter { address, range in
            guard continuous else { return true }
            // Paired LSB CCs are ignored when the corresponding MSB was observed.
            if address.kind == .cc, (32..<64).contains(address.number),
               let coarse = captured[.init(kind: .cc, channel: address.channel, number: address.number - 32)],
               coarse.span >= 32 { return false }
            return range.span >= (address.kind == .pitchBend ? 4_096 : 32)
        }
        guard !candidates.isEmpty else { throw LearnError.insufficientRange }
        let unused = candidates.filter { pair in !bindings.contains { $0.address == pair.key } }
        guard let (address, range) = unused.sorted(by: { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            if lhs.key.channel != rhs.key.channel { return lhs.key.channel < rhs.key.channel }
            if lhs.key.number != rhs.key.number { return lhs.key.number < rhs.key.number }
            return lhs.key.kind.rawValue < rhs.key.kind.rawValue
        }).first else { throw LearnError.duplicateAddress }

        bindings.append(ControllerBinding(address: address, target: target,
            behavior: continuous ? .absolute : (target.control == .play ? .toggle : .momentary),
            min: continuous ? range.min : nil, max: continuous ? range.max : nil,
            inverted: continuous && range.first > range.last ? true : nil))
        skipStep()
    }

    public mutating func retryStep() { captured.removeAll() }

    public mutating func skipStep() {
        if currentStep != nil { index += 1 }
        retryStep()
    }

    public func profile(id: String, name: String) throws -> ControllerProfile {
        guard currentStep == nil else { throw LearnError.unfinished }
        return try ControllerProfile(id: id, name: name, verification: .learned, bindings: bindings)
    }

    private struct RangeCapture: Sendable {
        let first: UInt16
        var min: UInt16
        var max: UInt16
        var last: UInt16
        var count = 0
        var span: UInt16 { max - min }

        init(first: UInt16) {
            self.first = first
            min = first
            max = first
            last = first
        }

        mutating func add(_ value: UInt16) {
            min = Swift.min(min, value)
            max = Swift.max(max, value)
            last = value
            count += 1
        }
    }
}
