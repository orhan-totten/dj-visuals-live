import Foundation
import OOCore

public enum ControlTarget: Codable, Equatable, Sendable {
    case action(Action), parameter(ParamID), presetSlot(Int), bankStep(Int)
}

public enum ControlCommand: Equatable, Sendable {
    case action(Action, ActionPhase), parameter(ParamID, Float), presetSlot(Int), bankStep(Int)

    static func activation(_ target: ControlTarget, phase: ActionPhase) -> Self? {
        switch target {
        case .action(let action): return .action(action, phase)
        case .presetSlot(let slot): return phase == .released ? nil : .presetSlot(slot)
        case .bankStep(let step): return phase == .released ? nil : .bankStep(step)
        case .parameter: return nil
        }
    }
}

public enum MIDISource: Codable, Equatable, Hashable, Sendable {
    case cc(channel: UInt8, number: UInt8)
    case cc14(channel: UInt8, number: UInt8)
    case nrpn(channel: UInt8, number: UInt16)
    case note(channel: UInt8, number: UInt8)
    case program(channel: UInt8, number: UInt8)
    case pitchBend(channel: UInt8)

    public var label: String {
        switch self {
        case .cc(let ch, let n): "Ch \(Int(ch) + 1) · CC \(n)"
        case .cc14(let ch, let n): "Ch \(Int(ch) + 1) · 14-bit CC \(n)"
        case .nrpn(let ch, let n): "Ch \(Int(ch) + 1) · NRPN \(n)"
        case .note(let ch, let n): "Ch \(Int(ch) + 1) · Note \(n)"
        case .program(let ch, let n): "Ch \(Int(ch) + 1) · Program \(n)"
        case .pitchBend(let ch): "Ch \(Int(ch) + 1) · Pitch Bend"
        }
    }

    var isValid: Bool {
        switch self {
        case .cc(let ch, let n), .note(let ch, let n), .program(let ch, let n): ch < 16 && n < 128
        case .cc14(let ch, let n): ch < 16 && n < 32
        case .nrpn(let ch, let n): ch < 16 && n < 16_384
        case .pitchBend(let ch): ch < 16
        }
    }
}

public enum MIDITakeover: String, Codable, CaseIterable, Sendable { case jump, pickup, scale }

public enum MIDIRelativeEncoding: String, Codable, CaseIterable, Sendable {
    case twosComplement, binaryOffset, signMagnitude

    public func delta(_ rawValue: UInt8) -> Int {
        let value = Int(rawValue & 127)
        switch self {
        case .twosComplement: return value < 64 ? value : value - 128
        case .binaryOffset: return value - 64
        case .signMagnitude: return value < 64 ? value : 64 - value
        }
    }
}

public struct MIDIBinding: Codable, Equatable, Identifiable, Sendable {
    public enum Input: Codable, Equatable, Sendable {
        case absolute(MIDITakeover)
        case relative(MIDIRelativeEncoding)
    }

    public enum Activation: String, Codable, Sendable { case momentary, latch }

    public var id: MIDISource { source }
    public var source: MIDISource
    public var target: ControlTarget
    public var input: Input
    public var activation: Activation

    public init(source: MIDISource, target: ControlTarget, input: Input = .absolute(.jump),
                activation: Activation = .momentary) {
        self.source = source
        self.target = target
        self.input = input
        self.activation = activation
    }
}

public struct MIDIMapping: Codable, Equatable, Sendable {
    public let schema = 1
    public var name: String
    public private(set) var bindings: [MIDIBinding]

    public init(name: String, bindings: [MIDIBinding] = []) {
        self.name = name
        self.bindings = []
        for binding in bindings { bind(binding) }
    }

    public mutating func bind(_ binding: MIDIBinding) {
        guard binding.source.isValid else { return }
        if let index = bindings.firstIndex(where: { $0.source == binding.source }) {
            bindings[index] = binding
        } else {
            bindings.append(binding)
        }
    }

    public mutating func unbind(_ source: MIDISource) { bindings.removeAll { $0.source == source } }

    private enum CodingKeys: String, CodingKey { case schema, name, bindings }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        _ = try ControlJSON.checkSchema(fields, key: .schema)
        let bindings = try fields.decode([MIDIBinding].self, forKey: .bindings)
        guard bindings.allSatisfy({ $0.source.isValid }) else {
            throw DecodingError.dataCorruptedError(forKey: .bindings, in: fields,
                                                   debugDescription: "Invalid MIDI address")
        }
        self.init(name: try fields.decode(String.self, forKey: .name), bindings: bindings)
    }

    public static func load(from url: URL) throws -> Self { try ControlJSON.read(Self.self, from: url) }
    public func save(to url: URL) throws { try ControlJSON.write(self, to: url) }
}
