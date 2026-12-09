import CoreMIDI
import Darwin
import Foundation
import OOCore

/// Call port management and output methods on the control owner. Input callbacks are Sendable
/// and may arrive on a CoreMIDI thread. Input connections never grant permission to send.
public final class CoreMIDIInput {
    public struct Endpoint: Equatable, Sendable {
        public let id: Int32
        public let name: String
        public var deviceKey: String { String(id) }
        fileprivate let reference: MIDIEndpointRef
    }

    public struct Input: Equatable, Sendable {
        public let sourceID: Int32
        public let bytes: [UInt8]
        public let time: SignalTime
        public var deviceKey: String { String(sourceID) }
    }

    public enum Failure: Error, Equatable {
        case coreMIDI(OSStatus)
        case outputDisabled(Int32)
        case missingDestination(Int32)
        case invalidMessage
    }

    private var client: MIDIClientRef = 0
    private var input: MIDIPortRef = 0
    private var output: MIDIPortRef = 0
    private var connected: [Int32: MIDIEndpointRef] = [:]

    public init(receive: @escaping @Sendable (Input) -> Void,
                endpointsChanged: @escaping @Sendable () -> Void = {}) throws {
        try Self.check(MIDIClientCreateWithBlock("On One Controls" as CFString, &client) { @Sendable note in
            switch note.pointee.messageID {
            case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged:
                endpointsChanged()
            default: break
            }
        })
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let numerator = UInt64(timebase.numer)
        let denominator = max(1, UInt64(timebase.denom))
        do {
            try Self.check(MIDIInputPortCreateWithProtocol(client, "Controls In" as CFString, ._1_0, &input) {
                @Sendable eventList, context in
                guard let context else { return }
                let id = Int32(bitPattern: UInt32(truncatingIfNeeded: UInt(bitPattern: context) - 1))
                Self.receive(eventList, source: id, numerator: numerator, denominator: denominator, handler: receive)
            })
            try Self.check(MIDIOutputPortCreate(client, "Controller LED Out" as CFString, &output))
        } catch {
            dispose()
            throw error
        }
    }

    deinit { dispose() }

    public var sources: [Endpoint] { (0..<MIDIGetNumberOfSources()).compactMap { Self.endpoint(MIDIGetSource($0)) } }
    public var destinations: [Endpoint] { (0..<MIDIGetNumberOfDestinations()).compactMap { Self.endpoint(MIDIGetDestination($0)) } }

    /// Omitting ids listens to all available sources, including virtual sources.
    /// The returned IDs were disconnected and can be released on the action router.
    @discardableResult
    public func refreshSources(ids: Set<Int32>? = nil) throws -> [Int32] {
        let wanted = Dictionary(sources.filter { ids?.contains($0.id) ?? true }.map { ($0.id, $0.reference) },
                                uniquingKeysWith: { first, _ in first })
        // Connect additions first so a failure preserves existing input connections.
        var additions: [Int32: MIDIEndpointRef] = [:]
        do {
            for (id, reference) in wanted where connected[id] != reference {
                let context = UnsafeMutableRawPointer(bitPattern: UInt(UInt32(bitPattern: id)) + 1)
                try Self.check(MIDIPortConnectSource(input, reference, context))
                additions[id] = reference
            }
        } catch {
            for reference in additions.values { MIDIPortDisconnectSource(input, reference) }
            throw error
        }
        let removed = connected.filter { wanted[$0.key] != $0.value }
        for (id, reference) in removed {
            MIDIPortDisconnectSource(input, reference)
            connected[id] = nil
        }
        connected.merge(additions) { _, new in new }
        return Array(removed.keys)
    }

    public func send(_ packets: [[UInt8]], to id: Int32, policy: MIDIOutputPolicy) throws {
        guard policy.permits(id) else { throw Failure.outputDisabled(id) }
        guard let destination = destinations.first(where: { $0.id == id }) else { throw Failure.missingDestination(id) }
        let encoded = try packets.flatMap(Self.words)
        try Self.withEventList(encoded) { list in try Self.check(MIDISendEventList(output, destination.reference, list)) }
    }

    private func dispose() {
        if input != 0 { MIDIPortDispose(input); input = 0 }
        if output != 0 { MIDIPortDispose(output); output = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
    }

    private static func endpoint(_ ref: MIDIEndpointRef) -> Endpoint? {
        var id: Int32 = 0
        guard ref != 0, MIDIObjectGetIntegerProperty(ref, kMIDIPropertyUniqueID, &id) == 0 else { return nil }
        var name: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(ref, kMIDIPropertyDisplayName, &name)
        return Endpoint(id: id, name: name.map { $0.takeRetainedValue() as String } ?? String(id), reference: ref)
    }

    private static func receive(_ list: UnsafePointer<MIDIEventList>, source: Int32,
                                numerator: UInt64, denominator: UInt64, handler: (Input) -> Void) {
        let offset = MemoryLayout<MIDIEventList>.offset(of: \.packet)!
        let wordOffset = MemoryLayout<MIDIEventPacket>.offset(of: \.words)!
        var packet = UnsafeRawPointer(list).advanced(by: offset).assumingMemoryBound(to: MIDIEventPacket.self)
        let lengths = [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4]
        for _ in 0..<list.pointee.numPackets {
            let words = UnsafeRawPointer(packet).advanced(by: wordOffset).assumingMemoryBound(to: UInt32.self)
            let count = Int(packet.pointee.wordCount)
            var bytes: [UInt8] = []
            var index = 0
            while index < count {
                let word = words[index]
                let type = Int(word >> 28)
                index += lengths[type]
                guard type == 2 else { continue }
                let status = UInt8(truncatingIfNeeded: word >> 16)
                guard (0x80...0xEF).contains(status) else { continue }
                bytes.append(status)
                bytes.append(UInt8((word >> 8) & 127))
                if status >> 4 != 0xC && status >> 4 != 0xD { bytes.append(UInt8(word & 127)) }
            }
            if !bytes.isEmpty {
                let ticks = packet.pointee.timeStamp
                let nanos = (ticks / denominator) * numerator + (ticks % denominator) * numerator / denominator
                handler(Input(sourceID: source, bytes: bytes, time: ticks == 0 ? .now : SignalTime(nanoseconds: nanos)))
            }
            packet = UnsafePointer(MIDIEventPacketNext(packet))
        }
    }

    static func words(_ bytes: [UInt8]) throws -> [[UInt32]] {
        guard let status = bytes.first else { throw Failure.invalidMessage }
        if status == 0xF0 {
            guard bytes.count >= 2, bytes.last == 0xF7, bytes.dropFirst().dropLast().allSatisfy({ $0 < 128 })
            else { throw Failure.invalidMessage }
            let payload = Array(bytes.dropFirst().dropLast())
            if payload.isEmpty { return [[0x30000000, 0]] }
            return stride(from: 0, to: payload.count, by: 6).map { start in
                let end = min(start + 6, payload.count)
                let type: UInt8
                if start == 0 { type = end == payload.count ? 0 : 1 }
                else { type = end == payload.count ? 3 : 2 }
                let body = payload[start..<end] + Array(repeating: UInt8(0), count: 6 - (end - start))
                return [pack([0x30, type << 4 | UInt8(end - start), body[0], body[1]]),
                        pack(Array(body[2..<6]))]
            }
        }
        let expectedLength = status >> 4 == 0xC || status >> 4 == 0xD ? 2 : 3
        guard (0x80...0xEF).contains(status), bytes.count == expectedLength, bytes.dropFirst().allSatisfy({ $0 < 128 })
        else { throw Failure.invalidMessage }
        return [[pack([0x20, status, bytes[1], bytes.count == 3 ? bytes[2] : 0])]]
    }

    static func withEventList(_ packets: [[UInt32]], _ use: (UnsafePointer<MIDIEventList>) throws -> Void) throws {
        guard !packets.isEmpty else { return }
        let size = MemoryLayout<MIDIEventList>.size + packets.count * MemoryLayout<MIDIEventPacket>.size
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIEventList>.alignment)
        defer { buffer.deallocate() }
        let list = buffer.bindMemory(to: MIDIEventList.self, capacity: 1)
        var tail = MIDIEventListInit(list, ._1_0)
        for words in packets {
            tail = MIDIEventListAdd(list, size, tail, 0, words.count, words)
        }
        try use(UnsafePointer(list))
    }

    private static func pack(_ bytes: [UInt8]) -> UInt32 {
        bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func check(_ status: OSStatus) throws {
        if status != 0 { throw Failure.coreMIDI(status) }
    }
}
