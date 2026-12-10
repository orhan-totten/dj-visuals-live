import Foundation
import OOCore

public enum ControllerControl: String, Codable, Sendable {
    case crossfader, play, channelFader, eqLow, eqMid, eqHigh, filter, pad, loadTrack, jogTouch, pitch
    /// A channel's crossfader assign switch (left / THRU / right).
    case crossfaderAssign
    /// Jog wheel rotation, sent as relative ticks.
    case jog

    var isRelative: Bool { self == .jog }

    /// Knobs and faders with a centre detent, where 12 o'clock means "no change".
    var isCentred: Bool {
        switch self {
        case .eqLow, .eqMid, .eqHigh, .filter, .pitch, .crossfader: true
        default: false
        }
    }

    var isContinuous: Bool {
        switch self {
        case .play, .pad, .loadTrack, .jogTouch: false
        default: true
        }
    }
}

public struct ControllerTarget: Codable, Hashable, Sendable {
    public let control: ControllerControl
    public let deck: DeckID?
    public let pad: Int?

    public init(_ control: ControllerControl, deck: DeckID? = nil, pad: Int? = nil) {
        self.control = control
        self.deck = deck
        self.pad = pad
    }

    fileprivate var isValid: Bool {
        guard (control == .crossfader) == (deck == nil) else { return false }
        return control == .pad ? pad.map { (1...16).contains($0) } == true : pad == nil
    }
}

public struct ControllerMIDIMessage: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case note, cc, pitchBend, programChange }

    public struct Address: Codable, Hashable, Sendable {
        public let kind: Kind
        public let channel: UInt8
        public let number: UInt8

        /// Channels in profile JSON are zero-based. Pitch bend uses number zero.
        public init(kind: Kind, channel: UInt8, number: UInt8 = 0) {
            self.kind = kind
            self.channel = channel
            self.number = number
        }

        var isValid: Bool {
            channel < 16 && number < 128 && (kind != .pitchBend || number == 0)
        }
    }

    public let address: Address
    public let value: UInt16

    public init?(_ bytes: [UInt8]) {
        guard let status = bytes.first else { return nil }
        let command = status >> 4
        let channel = status & 0x0f
        let count = command == 0xc ? 2 : 3
        guard bytes.count == count, bytes.dropFirst().allSatisfy({ $0 < 128 }) else { return nil }
        let number = bytes[1]
        switch command {
        case 0x8, 0x9:
            address = Address(kind: .note, channel: channel, number: number)
            value = command == 0x9 ? UInt16(bytes[2]) : 0
        case 0xb:
            address = Address(kind: .cc, channel: channel, number: number)
            value = UInt16(bytes[2])
        case 0xc:
            address = Address(kind: .programChange, channel: channel, number: number)
            value = UInt16(number)
        case 0xe:
            address = Address(kind: .pitchBend, channel: channel)
            value = (UInt16(bytes[2]) << 7) | UInt16(number)
        default: return nil
        }
    }
}

public struct ControllerBinding: Codable, Equatable, Sendable {
    /// `relative`: ticks centred on 64 (65 = one forward, 63 = one back), as Pioneer sends.
    /// `twosComplement`: 1 = one forward, 127 = one back, as Numark, Denon and Rane send.
    public enum Behavior: String, Codable, Sendable { case absolute, momentary, toggle, relative, twosComplement }

    public let address: ControllerMIDIMessage.Address
    public let target: ControllerTarget
    public let behavior: Behavior
    public let min: UInt16?
    public let max: UInt16?
    public let inverted: Bool?

    public init(address: ControllerMIDIMessage.Address, target: ControllerTarget, behavior: Behavior,
                min: UInt16? = nil, max: UInt16? = nil, inverted: Bool? = nil) {
        self.address = address
        self.target = target
        self.behavior = behavior
        self.min = min
        self.max = max
        self.inverted = inverted
    }

    var upperLimit: UInt16 { address.kind == .pitchBend ? 16_383 : 127 }

    fileprivate var isValid: Bool {
        address.isValid && target.isValid
            && (target.control.isRelative
                ? (behavior == .relative || behavior == .twosComplement) && address.kind == .cc
                : target.control.isContinuous == (behavior == .absolute))
            && (min ?? 0) < (max ?? upperLimit) && (max ?? upperLimit) <= upperLimit
    }

    func normalized(_ value: UInt16) -> Float {
        let lower = Float(min ?? 0)
        let upper = Float(max ?? upperLimit)
        var value = Swift.min(1, Swift.max(0, (Float(value) - lower) / (upper - lower)))
        if target.control.isCentred { value = Self.centred(value, steps: upper - lower) }
        return inverted == true ? 1 - value : value
    }

    /// A 0…127 knob has no exact middle: its detent sends 63 or 64. Anything within a step and a half of the
    /// middle reads exactly 0.5, and the rest of the travel is stretched so the ends still reach 0 and 1.
    static func centred(_ value: Float, steps: Float) -> Float {
        let dead = 1.5 / Swift.max(steps, 1)
        if abs(value - 0.5) <= dead { return 0.5 }
        return value < 0.5 ? value / (0.5 - dead) * 0.5 : 0.5 + (value - 0.5 - dead) / (0.5 - dead) * 0.5
    }
}

public struct ControllerProfile: Codable, Equatable, Sendable {
    public enum ProfileError: Error { case invalidProfile }
    public enum Verification: String, Codable, Sendable { case unverified, learned }

    public let schema: Int
    public let id: String
    public let name: String
    public let verification: Verification
    public let bindings: [ControllerBinding]

    public init(id: String, name: String, verification: Verification, bindings: [ControllerBinding]) throws {
        schema = 1
        self.id = id
        self.name = name
        self.verification = verification
        self.bindings = bindings
        try validate()
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(Int.self, forKey: .schema)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        verification = try values.decode(Verification.self, forKey: .verification)
        bindings = try values.decode([ControllerBinding].self, forKey: .bindings)
        try validate()
    }

    public static func bundledProfiles() throws -> [Self] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Profiles") ?? []
        return try urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try JSONDecoder().decode(Self.self, from: Data(contentsOf: $0)) }
    }

    private func validate() throws {
        guard schema == 1, !id.isEmpty, !name.isEmpty, bindings.allSatisfy(\.isValid),
              Set(bindings.map(\.address)).count == bindings.count,
              // A jog may have two sources (the platter top and its outer ring); other controls have one.
              Set(bindings.filter { !$0.target.control.isRelative }.map(\.target)).count
                  == bindings.filter { !$0.target.control.isRelative }.count else { throw ProfileError.invalidProfile }
    }
}

public struct ControllerInput: Equatable, Sendable {
    public let target: ControllerTarget
    public let value: Float
    public let toggles: Bool
    /// Relative controls (the jog): ticks moved, positive forwards.
    public let delta: Float

    public init(_ target: ControllerTarget, value: Float, toggles: Bool = false, delta: Float = 0) {
        self.target = target
        self.value = value
        self.toggles = toggles
        self.delta = delta
    }
}

public struct ControllerMapper: Sendable {
    private let bindings: [ControllerMIDIMessage.Address: ControllerBinding]
    private var buttonsDown: Set<ControllerMIDIMessage.Address> = []

    public init(profile: ControllerProfile) {
        bindings = Dictionary(uniqueKeysWithValues: profile.bindings.map { ($0.address, $0) })
    }

    public mutating func consume(_ message: ControllerMIDIMessage) -> ControllerInput? {
        guard let binding = bindings[message.address] else { return nil }
        if binding.behavior == .relative || binding.behavior == .twosComplement {
            let raw = Int(message.value)
            let ticks = binding.behavior == .relative ? raw - 64 : (raw < 64 ? raw : raw - 128)
            guard ticks != 0 else { return nil }
            return ControllerInput(binding.target, value: 0, delta: Float(binding.inverted == true ? -ticks : ticks))
        }
        if binding.behavior == .absolute {
            return ControllerInput(binding.target, value: binding.normalized(message.value))
        }
        let pressed = message.address.kind == .note ? message.value > 0 : binding.normalized(message.value) >= 0.5
        if pressed {
            guard buttonsDown.insert(message.address).inserted else { return nil }
            return ControllerInput(binding.target, value: 1, toggles: binding.behavior == .toggle)
        }
        guard buttonsDown.remove(message.address) != nil, binding.behavior == .momentary else { return nil }
        return ControllerInput(binding.target, value: 0)
    }
}

public extension ControllerProfile {
    /// Whether a CoreMIDI source name belongs to this profile's controller: "DDJ-FLX4" matches
    /// profile "ddj-flx4". Case, spaces and punctuation are ignored.
    func matches(deviceName: String) -> Bool {
        let squash = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let key = squash(id)
        return !key.isEmpty && squash(deviceName).contains(key)
    }
}
