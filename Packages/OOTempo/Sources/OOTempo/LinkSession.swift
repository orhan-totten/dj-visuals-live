import COOLink
import OOCore

public enum LinkSessionError: Error, Equatable {
    case invalidTempo
    case unavailable
}

public struct LinkReading: Equatable, Sendable {
    public let peerCount: Int
    public let bpm: Double
    public let beat: Double
    /// Position in the Link quantum, in beats from zero to four.
    public let phase: Double
    public let lastBeatTime: SignalTime
    public let nextBeatTime: SignalTime
}

/// A real Ableton Link participant on loopback. Call from a control or analysis thread.
public final class LinkSession: @unchecked Sendable {
    private let session: OpaquePointer

    public init(bpm: Double = 120, enabled: Bool = true) throws {
        guard (20...999).contains(bpm) else { throw LinkSessionError.invalidTempo }
        guard let session = OOLinkCreate(bpm) else { throw LinkSessionError.unavailable }
        self.session = session
        if enabled { try setEnabled(true) }
    }

    deinit { OOLinkDestroy(session) }

    public func setEnabled(_ enabled: Bool) throws {
        guard OOLinkEnable(session, enabled) else { throw LinkSessionError.unavailable }
    }

    /// A simulator peer can change the shared tempo. The follower only reads session state.
    public func setTempo(_ bpm: Double, at time: SignalTime = .now) throws {
        guard (20...999).contains(bpm) else { throw LinkSessionError.invalidTempo }
        guard OOLinkSetTempo(session, bpm, time.nanoseconds) else { throw LinkSessionError.unavailable }
    }

    public func read(at time: SignalTime = .now) -> LinkReading? {
        var reading = OOLinkReading()
        guard OOLinkRead(session, time.nanoseconds, &reading) else { return nil }
        return LinkReading(peerCount: reading.peers, bpm: reading.tempo, beat: reading.beat, phase: reading.phase,
                           lastBeatTime: Self.time(micros: reading.lastBeatMicros),
                           nextBeatTime: Self.time(micros: reading.nextBeatMicros))
    }

    private static func time(micros: Int64) -> SignalTime {
        guard micros > 0 else { return SignalTime(nanoseconds: 0) }
        let (nanoseconds, overflow) = UInt64(micros).multipliedReportingOverflow(by: 1_000)
        return SignalTime(nanoseconds: overflow ? .max : nanoseconds)
    }
}
