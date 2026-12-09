import Dispatch

public enum OOLog {
    public static let subsystem = "com.onone.visuals"
}

public struct SignalTime: Codable, Comparable, Sendable, BitwiseCopyable {
    public let nanoseconds: UInt64

    public init(nanoseconds: UInt64) { self.nanoseconds = nanoseconds }
    public static var now: Self { Self(nanoseconds: DispatchTime.now().uptimeNanoseconds) }
    public var seconds: Double { Double(nanoseconds) / 1_000_000_000 }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }
}

public struct SignalSample<Value: Sendable>: Sendable {
    public let value: Value
    public let timestamp: SignalTime

    public init(_ value: Value, at timestamp: SignalTime) {
        self.value = value
        self.timestamp = timestamp
    }
}

extension SignalSample: Equatable where Value: Equatable {}

public struct AudioFeatures: Equatable, Sendable, BitwiseCopyable {
    public var rms: Float = 0
    public var peak: Float = 0
    /// Source levels in dBFS before manual and automatic gain.
    public var rmsDBFS: Float = -120
    public var peakDBFS: Float = -120
    public var automaticGainDB: Float = 0
    public var lufsShort: Float = -120
    public var sub: Float = 0
    public var kick: Float = 0
    public var bass: Float = 0
    public var lowMid: Float = 0
    public var snareBody: Float = 0
    public var vocal: Float = 0
    public var presence: Float = 0
    public var hatsAir: Float = 0
    public var inputEQ: Float = 0
    public var centroid: Float = 0
    public var flatness: Float = 0
    public var flux: Float = 0
    public var stereoCorrelation: Float = 0
    public var stereoWidth: Float = 0
    public var energy: Float = 0
    public var build: Float = 0
    public var isBreakdown = false
    public var isSilent = true

    public init() {}
}

public struct TempoState: Equatable, Sendable, BitwiseCopyable {
    public enum Source: UInt8, Sendable, BitwiseCopyable { case unavailable, link, auto, tap }

    public var source: Source = .unavailable
    public var bpm: Double = 0
    public var beat: Double = 0
    public var beatPhase: Double = 0
    public var barPhase: Double = 0
    public var beatInBar: Int = 1
    public var bar: Int = 1
    public var phrase: Int = 1
    public var barInPhrase: Int = 1
    public var phraseLengthBars: Int = 8
    public var peerCount: Int = 0
    public var lastBeatTime: SignalTime?
    public var nextBeatTime: SignalTime?

    public init() {}
}

public enum DeckID: UInt8, Codable, Sendable, BitwiseCopyable {
    case a, b
}

public struct DeckState: Equatable, Sendable, BitwiseCopyable {
    public struct Channel: Equatable, Sendable, BitwiseCopyable {
        public var isPlaying = false
        public var fader: Float = 0
        public var eqLow: Float = 0.5
        public var eqMid: Float = 0.5
        public var eqHigh: Float = 0.5
        public var filter: Float = 0.5
        public var isJogTouched = false
        public var pitch: Float = 0

        public init() {}
    }

    public var a = Channel()
    public var b = Channel()
    public var liveDeck: DeckID?
    public var crossfader: Float = 0.5
    public var mixPosition: Float = 0.5
    public var transitionActive = false

    public init() {}
}

public struct SignalEvent: Equatable, Sendable, BitwiseCopyable {
    public enum Kind: UInt8, CaseIterable, Sendable, BitwiseCopyable {
        case kick, snare, hat, drop, breakdownStart, breakdownEnd, phraseStart, trackChanged, eqKill
    }

    public let kind: Kind
    public let deck: DeckID?
    public let strength: Float

    public init(_ kind: Kind, deck: DeckID? = nil, strength: Float = 1) {
        self.kind = kind
        self.deck = deck
        self.strength = strength
    }
}
