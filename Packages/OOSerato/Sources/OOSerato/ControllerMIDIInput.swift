import CoreAudio
import CoreMIDI
import OOCore

public struct ControllerMIDIError: Error, Sendable {
    public let status: OSStatus
}

/// Read-only connection to a caller-selected CoreMIDI source.
public final class ControllerMIDIInput {
    private let client: MIDIClientRef
    private let port: MIDIPortRef
    private let source: MIDIEndpointRef

    public init(source: MIDIEndpointRef, onMessage: @escaping @Sendable ([UInt8], SignalTime) -> Void) throws {
        var client: MIDIClientRef = 0
        try Self.check(MIDIClientCreateWithBlock("On One Serato" as CFString, &client, nil))
        var port: MIDIPortRef = 0
        do {
            try Self.check(MIDIInputPortCreateWithProtocol(client, "Controller Input" as CFString,
                ._1_0, &port, { @Sendable list, _ in
                    var receive = onMessage
                    withUnsafeMutablePointer(to: &receive) { context in
                        MIDIEventListForEachEvent(list, { context, hostTime, message in
                            guard let context, message.type == .channelVoice1 else { return }
                            let cv = message.channelVoice1
                            let status = UInt8(cv.status.rawValue << 4) | cv.channel
                            let bytes: [UInt8]
                            switch cv.status {
                            case .noteOn, .noteOff: bytes = [status, cv.note.number, cv.note.velocity]
                            case .controlChange: bytes = [status, cv.controlChange.index, cv.controlChange.data]
                            case .programChange: bytes = [status, cv.program]
                            case .pitchBend:
                                bytes = [status, UInt8(cv.pitchBend & 0x7f), UInt8(cv.pitchBend >> 7)]
                            default: return
                            }
                            let time = hostTime == 0 ? SignalTime.now :
                                SignalTime(nanoseconds: AudioConvertHostTimeToNanos(hostTime))
                            context.assumingMemoryBound(to: (@Sendable ([UInt8], SignalTime) -> Void).self)
                                .pointee(bytes, time)
                        }, context)
                    }
                }))
            try Self.check(MIDIPortConnectSource(port, source, nil))
        } catch {
            if port != 0 { MIDIPortDispose(port) }
            MIDIClientDispose(client)
            throw error
        }
        self.client = client
        self.port = port
        self.source = source
    }

    deinit {
        MIDIPortDisconnectSource(port, source)
        MIDIPortDispose(port)
        MIDIClientDispose(client)
    }

    private static func check(_ status: OSStatus) throws {
        if status != noErr { throw ControllerMIDIError(status: status) }
    }
}
