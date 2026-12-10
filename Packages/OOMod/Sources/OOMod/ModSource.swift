import Foundation
import OOCore

public enum ModSource: Sendable {
    public enum Band: String, CaseIterable, Sendable {
        case sub, kick, bass, lowMid, snareBody, vocal, presence, hatsAir, inputEQ
    }

    public enum DeckControl: String, CaseIterable, Sendable {
        case fader, filter, eqLow, eqMid, eqHigh, play, jogTouch
        /// How fast the jog wheel is turning, either way (0 still … 1 a hard spin or scratch).
        case jog
    }

    case band(Band)
    case event(SignalEvent.Kind)
    case centroid, energy, build, crossfader, mixPosition
    case deck(DeckID, DeckControl)
    case midiCC(device: String, channel: UInt8, controller: UInt8)
    case gameAxis(String)
    case constant(Float)
    case macro(ParamID)
    case lfo(LFO)

    public var id: String {
        switch self {
        case .band(let band): "audio.\(band.rawValue)"
        case .event(let event): "event.\(event)"
        case .centroid: "audio.centroid"
        case .energy: "audio.energy"
        case .build: "audio.build"
        case .crossfader: "deck.crossfader"
        case .mixPosition: "deck.mixPosition"
        case .deck(let deck, let control): "deck.\(deck).\(control.rawValue)"
        case .midiCC(let device, let channel, let controller): "midi.\(channel).\(controller).\(device)"
        case .gameAxis(let axis): "game.\(axis)"
        case .constant(let value): "constant.\(value)"
        case .macro(let id): "macro.\(id.rawValue)"
        case .lfo(let lfo): lfo.id
        }
    }

    public init?(id: String) {
        if id.hasPrefix("constant."), let value = Float(id.dropFirst(9)), value.isFinite {
            self = .constant(value)
        } else if id.hasPrefix("macro."), id.count > 6 {
            self = .macro(ParamID(rawValue: String(id.dropFirst(6))))
        } else if let lfo = LFO(id: id) {
            self = .lfo(lfo)
        } else if let source = Self.standard[id] {
            self = source
        } else {
            let parts = id.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
            if parts.count == 4, parts[0] == "midi", let channel = UInt8(parts[1]),
               channel < 16, let cc = UInt8(parts[2]), cc < 128 {
                self = .midiCC(device: String(parts[3]), channel: channel, controller: cc)
            } else if id.hasPrefix("game."), id.count > 5 {
                self = .gameAxis(String(id.dropFirst(5)))
            } else {
                return nil
            }
        }
    }

    private static let standard: [String: Self] = {
        var sources: [Self] = [.centroid, .energy, .build, .crossfader, .mixPosition]
        sources += Band.allCases.map(Self.band)
        sources += SignalEvent.Kind.allCases.map(Self.event)
        for deck in DeckID.allCases {
            sources += DeckControl.allCases.map { .deck(deck, $0) }
        }
        return Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
    }()
}

public struct LFO: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable {
        case sine, triangle, sawUp, sawDown, square, sampleAndHold, smoothRandom
    }

    public enum BeatRate: Double, CaseIterable, Sendable {
        case sixteenth = 0.25, eighth = 0.5, quarter = 1, half = 2
        case oneBar = 4, twoBars = 8, fourBars = 16, eightBars = 32
        case sixteenBars = 64, thirtyTwoBars = 128
    }

    public enum Rate: Equatable, Sendable {
        case beats(BeatRate)
        case hertz(Double)
    }

    public let shape: Shape
    public let rate: Rate
    public let seed: UInt64

    public init(_ shape: Shape, rate: Rate, seed: UInt64 = 0) {
        self.shape = shape
        self.rate = rate
        self.seed = seed
    }

    fileprivate var id: String {
        let rateID: String
        switch rate {
        case .beats(let rate): rateID = "beats:\(rate.rawValue)"
        case .hertz(let hz): rateID = "hz:\(hz)"
        }
        return "lfo:\(shape.rawValue):\(rateID):\(seed)"
    }

    fileprivate init?(id: String) {
        let parts = id.split(separator: ":")
        guard parts.count == 5, parts[0] == "lfo", let shape = Shape(rawValue: String(parts[1])),
              let speed = Double(parts[3]), speed.isFinite, speed > 0,
              let seed = UInt64(parts[4]) else { return nil }
        switch parts[2] {
        case "beats":
            guard let beatRate = BeatRate(rawValue: speed) else { return nil }
            self.init(shape, rate: .beats(beatRate), seed: seed)
        case "hz": self.init(shape, rate: .hertz(speed), seed: seed)
        default: return nil
        }
    }

    public func value(beat: Double?, elapsed: Double) -> Float {
        let position: Double
        switch rate {
        case .beats(let rate):
            guard let beat else { return 0 }
            position = beat / rate.rawValue
        case .hertz(let hz): position = elapsed * max(0, hz)
        }
        guard position.isFinite else { return 0 }
        let cycle = floor(position)
        let phase = Float(position - cycle)
        switch shape {
        case .sine: return (1 - cos(phase * 2 * .pi)) * 0.5
        case .triangle: return 1 - abs(2 * phase - 1)
        case .sawUp: return phase
        case .sawDown: return 1 - phase
        case .square: return phase < 0.5 ? 1 : 0
        case .sampleAndHold: return random(cycle)
        case .smoothRandom:
            let start = random(cycle)
            return start + (random(cycle + 1) - start) * Modulation.shaped(phase, curve: .sCurve)
        }
    }

    private func random(_ cycle: Double) -> Float {
        // SplitMix64 finalizer gives a repeatable sample anywhere on the timeline.
        var bits = (cycle == 0 ? 0 : cycle.bitPattern) &+ seed &+ 0x9E3779B97F4A7C15
        bits = (bits ^ (bits >> 30)) &* 0xBF58476D1CE4E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D049BB133111EB
        return Float((bits ^ (bits >> 31)) >> 40) / 16_777_215
    }
}
