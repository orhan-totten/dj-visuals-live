import Foundation
import OOCore

public enum CrossfaderCurve: String, Codable, Sendable {
    case linear, equalPower, cut

    public func gains(at position: Float) -> (a: Float, b: Float) {
        let position = unit(position)
        if position == 0 { return (1, 0) }
        if position == 1 { return (0, 1) }
        switch self {
        case .linear: return (1 - position, position)
        case .equalPower: return (cos(position * .pi / 2), sin(position * .pi / 2))
        case .cut: return (min(1, (1 - position) * 8), min(1, position * 8))
        }
    }
}

public enum SeratoEvent: Equatable, Sendable {
    case liveDeckChanged(DeckID?)
    case trackChanged(deck: DeckID?, track: SeratoTrack?)
    case trackLive(SeratoTrack)
    case eqKill(deck: DeckID, killed: Bool)
    case pad(deck: DeckID, number: Int, pressed: Bool)
    case loadRequested(DeckID)
}

/// Lives on the bridge's control thread. Beat positions can be fractional.
public struct DeckStateModel: Sendable {
    public private(set) var state = DeckState()
    public private(set) var nowPlaying: [DeckID: SeratoTrack] = [:]
    public private(set) var hasController: Bool
    public let curve: CrossfaderCurve
    public let liveBeats: Double
    private var currentEntries: [DeckID: SessionUpdate] = [:]
    private var fired: Set<DeckID> = []
    private var lastBeat: Double?
    private var liveSince: Double?
    private var newestEntry: SessionUpdate?
    private var fallbackFired = false
    private var bassKilled: Set<DeckID> = []

    public init(curve: CrossfaderCurve = .linear, liveBeats: Double = 8, hasController: Bool = false) {
        self.curve = curve
        self.liveBeats = liveBeats.isFinite ? max(0, liveBeats) : 8
        self.hasController = hasController
    }

    public var filterSweep: Float? {
        state.liveDeck.map { self[$0].filter }
    }

    public var gains: (a: Float, b: Float) {
        let gains = curve.gains(at: state.crossfader)
        return (state.a.isPlaying ? state.a.fader * gains.a : 0,
                state.b.isPlaying ? state.b.fader * gains.b : 0)
    }

    public mutating func setControllerAvailable(_ available: Bool) -> [SeratoEvent] {
        guard hasController != available else { return [] }
        hasController = available
        liveSince = nil
        if !available {
            state.a = DeckState.Channel()
            state.b = DeckState.Channel()
            state.crossfader = 0.5
            bassKilled.removeAll()
        }
        return refresh()
    }

    public mutating func consume(_ input: ControllerInput) -> [SeratoEvent] {
        guard input.value.isFinite else { return [] }
        let value = unit(input.value)
        if input.target.control == .crossfader {
            state.crossfader = value
            return refresh()
        }

        guard let deck = input.target.deck else { return [] }
        var events: [SeratoEvent] = []
        var channel = self[deck]
        switch input.target.control {
        case .crossfader: break
        case .play: channel.isPlaying = input.toggles ? !channel.isPlaying : value > 0
        case .channelFader: channel.fader = value
        case .eqLow:
            channel.eqLow = value
            let wasKilled = bassKilled.contains(deck)
            let killed = wasKilled ? value < 0.15 : value <= 0.10
            if killed != wasKilled {
                if killed { bassKilled.insert(deck) } else { bassKilled.remove(deck) }
                let gain = deck == .a ? gains.a : gains.b
                if gain > 0.01 { events.append(.eqKill(deck: deck, killed: killed)) }
            }
        case .eqMid: channel.eqMid = value
        case .eqHigh: channel.eqHigh = value
        case .filter: channel.filter = value
        case .pitch: channel.pitch = 2 * value - 1
        case .jogTouch: channel.isJogTouched = value > 0
        case .loadTrack:
            if value > 0 { events.append(.loadRequested(deck)) }
        case .pad:
            if let pad = input.target.pad { events.append(.pad(deck: deck, number: pad, pressed: value > 0)) }
        }
        self[deck] = channel
        events += refresh()
        return events
    }

    /// Apply a group of history writes together. Only the newest eligible entry
    /// fires the history-only rule trigger on startup or when the controller is absent.
    public mutating func consumeHistory(_ updates: [SessionUpdate]) -> [SeratoEvent] {
        var events: [SeratoEvent] = []
        for update in updates {
            let track = update.entry.track
            let sameAsNewest = newestEntry.map { sameTrack($0, update) } ?? false
            if sameAsNewest {
                if update.entry.ejected {
                    newestEntry = nil
                } else {
                    newestEntry = update
                }
            } else if !update.entry.ejected && isNewer(track, than: newestEntry?.entry.track) {
                newestEntry = update
                fallbackFired = false
            }

            guard let deck = track.deck else {
                if !update.entry.ejected && !sameAsNewest && !hasController {
                    events.append(.trackChanged(deck: nil, track: track))
                }
                continue
            }
            let existing = currentEntries[deck]
            let same = existing.map { sameTrack($0, update) } ?? false
            if update.entry.ejected {
                guard same else { continue }
                currentEntries.removeValue(forKey: deck)
                nowPlaying.removeValue(forKey: deck)
                events.append(.trackChanged(deck: deck, track: nil))
            } else {
                guard same || isNewer(track, than: existing?.entry.track) else { continue }
                currentEntries[deck] = update
                nowPlaying[deck] = track
                guard !same else { continue }
                events.append(.trackChanged(deck: deck, track: track))
            }
            fired.remove(deck)
            if state.liveDeck == deck { liveSince = lastBeat }
        }
        events += refresh()
        return events
    }

    public mutating func advance(toBeat beat: Double) -> [SeratoEvent] {
        guard beat.isFinite else { return [] }
        if let lastBeat, beat < lastBeat { liveSince = nil }
        lastBeat = beat
        return refresh()
    }

    private mutating func refresh() -> [SeratoEvent] {
        var events: [SeratoEvent] = []
        let previous = state.liveDeck
        let gains = gains
        let audibleA = gains.a > 0.01
        let audibleB = gains.b > 0.01
        state.transitionActive = hasController && audibleA && audibleB
        switch (audibleA, audibleB) {
        case (true, true): state.mixPosition = gains.b / (gains.a + gains.b)
        case (true, false): state.mixPosition = 0
        case (false, true): state.mixPosition = 1
        case (false, false): state.mixPosition = state.crossfader
        }

        if hasController {
            switch (audibleA, audibleB) {
            case (false, false): state.liveDeck = nil
            case (true, false): state.liveDeck = .a
            case (false, true): state.liveDeck = .b
            case (true, true):
                if abs(gains.a - gains.b) <= 0.02, let previous {
                    state.liveDeck = previous
                } else {
                    state.liveDeck = gains.a >= gains.b ? .a : .b
                }
            }
        } else {
            state.liveDeck = newestEntry?.entry.track.deck
        }

        if state.liveDeck != previous {
            liveSince = lastBeat
            events.append(.liveDeckChanged(state.liveDeck))
        }

        if hasController {
            guard let deck = state.liveDeck, let track = nowPlaying[deck], !fired.contains(deck) else {
                return events
            }
            if let lastBeat {
                if liveSince == nil { liveSince = lastBeat }
                guard lastBeat - (liveSince ?? lastBeat) >= liveBeats else { return events }
            } else if liveBeats > 0 {
                return events
            }
            fired.insert(deck)
            if let newestEntry, let entry = currentEntries[deck], sameTrack(newestEntry, entry) { fallbackFired = true }
            events.append(.trackLive(track))
        } else if !fallbackFired, let newest = newestEntry {
            fallbackFired = true
            if let deck = newest.entry.track.deck { fired.insert(deck) }
            events.append(.trackLive(newest.entry.track))
        }
        return events
    }

    private func sameTrack(_ lhs: SessionUpdate, _ rhs: SessionUpdate) -> Bool {
        let a = lhs.entry
        let b = rhs.entry
        guard lhs.file.path == rhs.file.path, a.track.deck == b.track.deck, a.row == b.row else { return false }
        if a.track.file != nil || b.track.file != nil {
            return a.track.file?.path == b.track.file?.path
        }
        return a.track.title == b.track.title && a.track.artist == b.track.artist
    }

    private func isNewer(_ track: SeratoTrack, than current: SeratoTrack?) -> Bool {
        guard let time = track.startedAt, let previous = current?.startedAt else { return true }
        return time >= previous
    }

    private subscript(_ deck: DeckID) -> DeckState.Channel {
        get { deck == .a ? state.a : state.b }
        set {
            if deck == .a { state.a = newValue } else { state.b = newValue }
        }
    }
}

private func unit(_ position: Float) -> Float {
    position.isFinite ? max(0, min(1, position)) : 0.5
}
