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

/// Mixer channels 1–4. Decks C and D were added after v1; channel 1 is `a`.
public enum DeckID: UInt8, Codable, CaseIterable, Sendable, BitwiseCopyable {
    case a, b, c, d

    /// The mixer channel number, 1–4.
    public var number: Int { Int(rawValue) + 1 }
    public var letter: String { ["A", "B", "C", "D"][Int(rawValue)] }
    /// Where the channel sits on the crossfader until the mixer says otherwise: 1 and 3 left, 2 and 4 right.
    public var defaultSide: CrossfaderSide { rawValue % 2 == 0 ? .left : .right }
}

/// A channel's crossfader assign switch. `thru` bypasses the crossfader.
public enum CrossfaderSide: UInt8, Codable, CaseIterable, Sendable, BitwiseCopyable {
    case left, thru, right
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
        public var side: CrossfaderSide = .left
        /// Jog wheel speed when it last moved: -1 (fast backwards) … 1 (fast forwards).
        public var jog: Float = 0
        /// When the jog wheel last moved, in `SignalTime` seconds.
        public var jogTime: Double = 0

        public init() {}

        /// The jog speed now: it fades to zero within a fifth of a second once the wheel stops sending.
        public func jogSpeed(at seconds: Double) -> Float {
            let age = seconds - jogTime
            guard age >= 0, age < 0.2 else { return 0 }
            return jog * Float(1 - age / 0.2)
        }
    }

    public var a = Channel()
    public var b = Channel()
    public var c = Channel()
    public var d = Channel()
    public var liveDeck: DeckID?
    public var crossfader: Float = 0.5
    /// 0 when only left-side channels are audible, 1 when only right-side ones are.
    public var mixPosition: Float = 0.5
    /// Two or more channels audible.
    public var transitionActive = false

    public init() {
        for deck in DeckID.allCases { self[deck: deck].side = deck.defaultSide }
    }

    public subscript(deck deck: DeckID) -> Channel {
        get {
            switch deck {
            case .a: a
            case .b: b
            case .c: c
            case .d: d
            }
        }
        set {
            switch deck {
            case .a: a = newValue
            case .b: b = newValue
            case .c: c = newValue
            case .d: d = newValue
            }
        }
    }

    /// The A/B look a channel drives: its crossfader side, or its natural side when it bypasses the crossfader.
    public func lookSide(of deck: DeckID) -> CrossfaderSide {
        let side = self[deck: deck].side
        return side == .thru ? deck.defaultSide : side
    }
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
