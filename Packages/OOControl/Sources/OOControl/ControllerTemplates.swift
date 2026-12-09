import Foundation
import OOCore
import OOMod

public enum MIDIControllerTemplate: String, Codable, CaseIterable, Sendable {
    case apcMiniMk2, launchpadMiniMK3, launchpadX, midiMix, nanoKONTROL2

    public var name: String {
        switch self {
        case .apcMiniMk2: "Akai APC Mini mk2"
        case .launchpadMiniMK3: "Novation Launchpad Mini MK3"
        case .launchpadX: "Novation Launchpad X"
        case .midiMix: "Akai MIDImix"
        case .nanoKONTROL2: "Korg nanoKONTROL2"
        }
    }

    public var setupMessages: [[UInt8]] {
        guard let product = launchpadProduct else { return [] }
        return [[0xF0, 0, 0x20, 0x29, 2, product, 0x0E, 1, 0xF7]]
    }

    public var mapping: MIDIMapping {
        var bindings = padAddresses.enumerated().map { index, number in
            let source: MIDISource = self == .nanoKONTROL2 ? .cc(channel: 0, number: number) : .note(channel: 0, number: number)
            return MIDIBinding(source: source, target: .action(.pad(index + 1)))
        }
        let faders: [UInt8]
        let bank: [MIDISource]
        let show: [(MIDISource, Action)]
        switch self {
        case .apcMiniMk2:
            faders = [48, 49, 50, 51, 52, 53]
            bank = [.note(channel: 0, number: 100), .note(channel: 0, number: 101)]
            show = [(.note(channel: 0, number: 112), .takePreview), (.note(channel: 0, number: 113), .blackout(.fade)),
                    (.note(channel: 0, number: 114), .drop), (.note(channel: 0, number: 115), .panic)]
        case .launchpadMiniMK3, .launchpadX:
            faders = []
            bank = [.cc(channel: 0, number: 93), .cc(channel: 0, number: 94)]
            show = [(.cc(channel: 0, number: 89), .takePreview), (.cc(channel: 0, number: 79), .blackout(.fade)),
                    (.cc(channel: 0, number: 69), .drop), (.cc(channel: 0, number: 59), .panic)]
        case .midiMix:
            faders = [19, 23, 27, 31, 49, 53]
            bank = [.note(channel: 0, number: 25), .note(channel: 0, number: 26)]
            show = [(.note(channel: 0, number: 27), .takePreview)]
        case .nanoKONTROL2:
            faders = [0, 1, 2, 3, 4, 5]
            bank = [.cc(channel: 0, number: 58), .cc(channel: 0, number: 59)]
            show = [(.cc(channel: 0, number: 41), .takePreview), (.cc(channel: 0, number: 42), .blackout(.fade)),
                    (.cc(channel: 0, number: 45), .drop), (.cc(channel: 0, number: 46), .panic)]
        }
        bindings += zip(faders, Modulation.macros).map { number, param in
            MIDIBinding(source: .cc(channel: 0, number: number), target: .parameter(param.id), input: .absolute(.pickup))
        }
        bindings += zip(bank, [-1, 1]).map { MIDIBinding(source: $0, target: .bankStep($1)) }
        bindings += show.map { MIDIBinding(source: $0, target: .action($1), activation: .latch) }
        return MIDIMapping(name: name, bindings: bindings)
    }

    fileprivate var launchpadProduct: UInt8? {
        switch self {
        case .launchpadMiniMK3: 0x0D
        case .launchpadX: 0x0C
        default: nil
        }
    }

    fileprivate var padAddresses: [UInt8] {
        switch self {
        case .apcMiniMk2: [24, 25, 26, 27, 16, 17, 18, 19, 8, 9, 10, 11, 0, 1, 2, 3]
        case .launchpadMiniMK3, .launchpadX: [41, 42, 43, 44, 31, 32, 33, 34, 21, 22, 23, 24, 11, 12, 13, 14]
        case .midiMix: (0..<8).map { $0 * 3 + 1 } + (0..<8).map { $0 * 3 + 3 }
        case .nanoKONTROL2: Array(32...39) + Array(48...55)
        }
    }
}

/// Permit messages only to explicitly selected endpoints, with a separate opt-in for the DJ controller.
public struct MIDIOutputPolicy: Sendable {
    public enum Role: Sendable { case lightingController, seratoController }
    public var destinations: [Int32: Role] = [:]
    public var allowSeratoOutput = false

    public init() {}

    public func permits(_ id: Int32) -> Bool {
        guard let role = destinations[id] else { return false }
        return role == .lightingController || allowSeratoOutput
    }
}

public struct MIDIPadFeedback: Sendable {
    private struct LED: Equatable, Sendable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let on: Bool
    }

    public let template: MIDIControllerTemplate
    private var previous: [LED] = []

    public init(template: MIDIControllerTemplate) { self.template = template }

    public mutating func invalidate() { previous.removeAll() }

    /// Returns the changes since the previous successful update. Invalidate after a failed send or reconnect.
    public mutating func update(colors: [PaletteColor?], queuedPad: Int?, at time: SignalTime) -> [[UInt8]] {
        var current: [LED] = []
        let blinkOn = (time.nanoseconds / 250_000_000) % 2 == 0
        for index in template.padAddresses.indices {
            let color = colors.indices.contains(index) ? colors[index] : nil
            let visible = (color != nil || index + 1 == queuedPad) && (index + 1 != queuedPad || blinkOn)
            let rgb = color ?? PaletteColor(red: 1, green: 1, blue: 1)
            current.append(LED(red: visible ? component(rgb.red) : 0, green: visible ? component(rgb.green) : 0,
                               blue: visible ? component(rgb.blue) : 0, on: visible))
        }
        let changes = current.indices.filter { !previous.indices.contains($0) || current[$0] != previous[$0] }
        defer { previous = current }
        guard !changes.isEmpty else { return [] }
        var data: [UInt8] = []
        var packets: [[UInt8]] = []
        for index in changes {
            let pad = template.padAddresses[index]
            let led = current[index]
            switch template {
            case .apcMiniMk2:
                data += [pad, pad, led.red >> 7, led.red & 127, led.green >> 7, led.green & 127, led.blue >> 7, led.blue & 127]
            case .launchpadMiniMK3, .launchpadX:
                data += [3, pad, led.red >> 1, led.green >> 1, led.blue >> 1]
            case .midiMix:
                packets.append([0x90, pad, led.on ? 127 : 0])
            case .nanoKONTROL2:
                packets.append([0xB0, pad, led.on ? 127 : 0])
            }
        }
        if template == .apcMiniMk2 {
            packets.append([0xF0, 0x47, 0x7F, 0x4F, 0x24, UInt8(data.count >> 7), UInt8(data.count & 127)] + data + [0xF7])
        } else if let product = template.launchpadProduct {
            packets.append([0xF0, 0, 0x20, 0x29, 2, product, 3] + data + [0xF7])
        }
        return packets
    }

    private func component(_ value: Float) -> UInt8 {
        value.isFinite ? UInt8((min(1, max(0, value)) * 255).rounded()) : 0
    }
}
