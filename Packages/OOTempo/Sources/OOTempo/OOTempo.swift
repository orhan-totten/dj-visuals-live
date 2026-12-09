import OOCore

public protocol TempoClock {
    func sample(at time: SignalTime) -> SignalSample<TempoState>
    func tap(at time: SignalTime)
    func resetDownbeat(at time: SignalTime)
}

public enum TempoGrid {
    public static let beatsPerBar = 4
}

public enum PhraseLength: Int, CaseIterable, Sendable {
    case eight = 8, sixteen = 16, thirtyTwo = 32
}

/// A positive value advances visual beat phase to compensate for display latency.
public struct AVOffset: Equatable, Sendable {
    public static let millisecondRange = -100...200
    public let milliseconds: Int

    public init(milliseconds: Int = 0) {
        self.milliseconds = min(Self.millisecondRange.upperBound, max(Self.millisecondRange.lowerBound, milliseconds))
    }

    public func adjustedTime(_ time: SignalTime) -> SignalTime {
        time.offset(seconds: Double(milliseconds) / 1_000)
    }
}

extension SignalTime {
    func offset(seconds: Double) -> SignalTime {
        Self.tempoTime(self.seconds + seconds)
    }

    static func tempoTime(_ seconds: Double) -> SignalTime {
        let nanoseconds = (seconds * 1e9).rounded()
        if nanoseconds <= 0 { return SignalTime(nanoseconds: 0) }
        if nanoseconds >= Double(UInt64.max) { return SignalTime(nanoseconds: .max) }
        return SignalTime(nanoseconds: UInt64(nanoseconds))
    }
}
