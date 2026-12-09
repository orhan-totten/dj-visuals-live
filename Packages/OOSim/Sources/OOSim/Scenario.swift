import Foundation
import OOCore

/// A scripted DJ set: tracks loading, play presses and fader moves on a timeline.
/// Times are seconds (`at`) or bars at the scenario BPM (`bar`, bar 1 starts at 0 s).
public struct SimScenario: Codable, Equatable, Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public struct Fader: Codable, Equatable, Sendable {
            public var deck: SimDeck
            public var value: Float
        }
        public struct EQ: Codable, Equatable, Sendable {
            public enum Band: String, Codable, Sendable { case low, mid, high, filter }
            public var deck: SimDeck
            public var band: Band
            public var value: Float
        }
        public struct Ramp: Codable, Equatable, Sendable {
            public var to: Float
            public var seconds: Double
        }

        public var at: Double?
        public var bar: Double?
        public var load: SimTrack?
        public var play: SimDeck?
        public var crossfader: Float?
        public var crossfade: Ramp?
        public var fader: Fader?
        public var eq: EQ?
        public var note: String?

        public init(at: Double? = nil, bar: Double? = nil, load: SimTrack? = nil, play: SimDeck? = nil,
                    crossfader: Float? = nil, crossfade: Ramp? = nil, fader: Fader? = nil, eq: EQ? = nil,
                    note: String? = nil) {
            self.at = at
            self.bar = bar
            self.load = load
            self.play = play
            self.crossfader = crossfader
            self.crossfade = crossfade
            self.fader = fader
            self.eq = eq
            self.note = note
        }
    }

    public var profile: String
    public var bpm: Double
    public var events: [Event]

    public init(profile: String = "ddj-flx4", bpm: Double = 124, events: [Event]) {
        self.profile = profile
        self.bpm = bpm
        self.events = events
    }

    public func seconds(of event: Event) -> Double {
        if let at = event.at { return max(0, at) }
        if let bar = event.bar { return max(0, (bar - 1) * 4 * 60 / max(1, bpm)) }
        return 0
    }

    /// A single control change at a moment; ramps are expanded into 30 Hz steps.
    public enum Step: Equatable, Sendable {
        case load(SimTrack)
        case play(SimDeck)
        case crossfader(Float)
        case fader(SimDeck, Float)
        case eq(SimDeck, Event.EQ.Band, Float)
        case note(String)
    }

    public func timeline() -> [(seconds: Double, step: Step)] {
        var steps: [(Double, Step)] = []
        var crossfader: Float = 0.5
        let ordered = events.enumerated().sorted { (seconds(of: $0.element), $0.offset) < (seconds(of: $1.element), $1.offset) }
        for (_, event) in ordered {
            let time = seconds(of: event)
            if let note = event.note { steps.append((time, .note(note))) }
            if let track = event.load { steps.append((time, .load(track))) }
            if let deck = event.play { steps.append((time, .play(deck))) }
            if let value = event.crossfader {
                crossfader = value
                steps.append((time, .crossfader(value)))
            }
            if let ramp = event.crossfade {
                let count = max(1, Int(ramp.seconds * 30))
                let start = crossfader
                for index in 1...count {
                    let t = Float(index) / Float(count)
                    steps.append((time + ramp.seconds * Double(t), .crossfader(start + (ramp.to - start) * t)))
                }
                crossfader = ramp.to
            }
            if let fader = event.fader { steps.append((time, .fader(fader.deck, fader.value))) }
            if let eq = event.eq { steps.append((time, .eq(eq.deck, eq.band, eq.value))) }
        }
        return steps.sorted { $0.0 < $1.0 }.map { (seconds: $0.0, step: $0.1) }
    }

    /// Two tracks, a blend from bar 17 and a bass swap at bar 25.
    public static let example = SimScenario(profile: "ddj-flx4", bpm: 124, events: [
        Event(at: 0, note: "Deck A starts"),
        Event(at: 0, load: SimTrack(deck: .a, title: "Night Drive", artist: "OOSim", genre: "House", bpm: 124)),
        Event(at: 0, crossfader: 0),
        Event(at: 0, fader: .init(deck: .a, value: 1)),
        Event(at: 0.2, play: .a),
        Event(bar: 9, load: SimTrack(deck: .b, title: "Sunrise Tool", artist: "OOSim", genre: "Techno", bpm: 124)),
        Event(bar: 15, note: "Deck B starts, blend in"),
        Event(bar: 15, fader: .init(deck: .b, value: 1)),
        Event(bar: 15, play: .b),
        Event(bar: 17, crossfade: .init(to: 1, seconds: 15.5)),
        Event(bar: 25, note: "Bass swap"),
        Event(bar: 25, eq: .init(deck: .a, band: .low, value: 0)),
        Event(bar: 25, eq: .init(deck: .b, band: .low, value: 0.5)),
        Event(bar: 29, fader: .init(deck: .a, value: 0)),
        Event(bar: 33, note: "Deck B alone"),
    ])
}
