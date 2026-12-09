import OOCore

public enum MIDIMessage: Equatable, Sendable {
    case cc(channel: UInt8, number: UInt8, value: UInt8)
    case cc14(channel: UInt8, number: UInt8, value: UInt16)
    case nrpn(channel: UInt8, number: UInt16, value: UInt16)
    case note(channel: UInt8, number: UInt8, velocity: UInt8)
    case program(channel: UInt8, number: UInt8)
    case pitchBend(channel: UInt8, value: UInt16)
}

/// MIDI 1.0 stream parser. Keep one instance per input port.
public struct MIDIStreamDecoder: Sendable {
    private struct Channel: Sendable {
        var msb: [UInt8: UInt8] = [:]
        var lsb: [UInt8: UInt8] = [:]
        var nrpnMSB: UInt8?
        var nrpnLSB: UInt8?
        var dataMSB: UInt8?
        var dataLSB: UInt8 = 0
    }

    private var channels = Array(repeating: Channel(), count: 16)
    private var status: UInt8?
    private var dataByte: UInt8?
    private var systemBytes = 0
    private var inSysEx = false

    public init() {}

    public mutating func decode(_ bytes: some Sequence<UInt8>) -> [MIDIMessage] {
        var messages: [MIDIMessage] = []
        for byte in bytes {
            if byte >= 0xF8 { continue }  // Real-time messages can interrupt any other message.
            if byte >= 0x80 {
                status = nil
                dataByte = nil
                systemBytes = 0
                inSysEx = byte == 0xF0
                if byte < 0xF0 { status = byte }
                if byte == 0xF1 || byte == 0xF3 { systemBytes = 1 }
                if byte == 0xF2 { systemBytes = 2 }
                continue
            }
            if inSysEx { continue }
            if systemBytes > 0 {
                systemBytes -= 1
                continue
            }
            guard let status else { continue }
            let channel = status & 0x0F
            let kind = status & 0xF0
            if kind == 0xC0 {
                messages.append(.program(channel: channel, number: byte))
                continue
            }
            if kind == 0xD0 { continue }
            guard let first = dataByte else {
                dataByte = byte
                continue
            }
            dataByte = nil
            switch kind {
            case 0x80, 0x90:
                messages.append(.note(channel: channel, number: first, velocity: kind == 0x80 ? 0 : byte))
            case 0xB0:
                messages.append(.cc(channel: channel, number: first, value: byte))
                Self.decodeCC(first, value: byte, channel: channel, state: &channels[Int(channel)], into: &messages)
            case 0xE0:
                messages.append(.pitchBend(channel: channel, value: Self.combine(byte, first)))
            default:
                break
            }
        }
        return messages
    }

    private static func decodeCC(_ number: UInt8, value: UInt8, channel: UInt8, state: inout Channel,
                                 into messages: inout [MIDIMessage]) {
        if number < 32 {
            state.msb[number] = value
            messages.append(.cc14(channel: channel, number: number, value: combine(value, state.lsb[number] ?? 0)))
        } else if number < 64 {
            let pair = number - 32
            state.lsb[pair] = value
            if let msb = state.msb[pair] { messages.append(.cc14(channel: channel, number: pair, value: combine(msb, value))) }
        }
        switch number {
        case 99, 98:
            if number == 99 { state.nrpnMSB = value } else { state.nrpnLSB = value }
            state.dataMSB = nil
            state.dataLSB = 0
        case 101, 100, 121:
            state.nrpnMSB = nil
            state.nrpnLSB = nil
            state.dataMSB = nil
            state.dataLSB = 0
            if number == 121 {
                state.msb.removeAll()
                state.lsb.removeAll()
            }
        case 6, 38, 96, 97:
            guard let high = state.nrpnMSB, let low = state.nrpnLSB, (high, low) != (127, 127) else { return }
            if number == 6 { state.dataMSB = value }
            if number == 38 { state.dataLSB = value }
            guard let dataMSB = state.dataMSB else { return }
            var combined = combine(dataMSB, state.dataLSB)
            if number == 96 { combined = min(16_383, combined + 1) }
            if number == 97 { combined = max(1, combined) - 1 }
            state.dataMSB = UInt8(combined >> 7)
            state.dataLSB = UInt8(combined & 127)
            messages.append(.nrpn(channel: channel, number: combine(high, low), value: combined))
        default:
            break
        }
    }

    private static func combine(_ high: UInt8, _ low: UInt8) -> UInt16 { UInt16(high) << 7 | UInt16(low) }
}
