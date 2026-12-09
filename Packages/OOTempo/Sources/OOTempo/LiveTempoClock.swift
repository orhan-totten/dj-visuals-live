import Foundation
import OOCore

/// The app's tempo source (SPEC §5.2): Ableton Link when a peer such as Serato is on the
/// session, otherwise the kick-locked auto tracker, otherwise tap tempo. Counts beats,
/// bars and phrases from a downbeat the operator can reset. Thread-safe.
public final class LiveTempoClock: TempoClock, @unchecked Sendable {
    private let lock = NSLock()
    private let link: LinkSession?
    private var tracker = BeatTracker()
    private var taps = TapBeatClock()
    /// Raw beat number that counts as bar 1, beat 1 of a phrase.
    private var downbeat: Double = 0
    private var phraseBars = PhraseLength.eight.rawValue
    private var offset = AVOffset()

    /// - Parameter link: pass nil to run without Link (tests, or when Link is unavailable).
    public init(link: LinkSession? = try? LinkSession(bpm: 120)) {
        self.link = link
    }

    public func configure(phraseLength: Int, offset: AVOffset) {
        lock.withLock {
            phraseBars = PhraseLength(rawValue: phraseLength)?.rawValue ?? PhraseLength.eight.rawValue
            self.offset = offset
        }
    }

    /// Feed kick onsets from audio analysis so the auto tracker can lock on without Link.
    public func observe(_ event: SignalSample<SignalEvent>) {
        guard event.value.kind == .kick else { return }
        lock.withLock { tracker.observe(event) }
    }

    public func tap(at time: SignalTime) {
        lock.withLock { taps.tap(at: time) }
    }

    /// The current beat becomes bar 1, beat 1 of a new phrase.
    public func resetDownbeat(at time: SignalTime) {
        lock.withLock {
            if let reading = rawBeat(at: time) { downbeat = reading.beat.rounded() }
            taps.resetPhase(at: time)
            tracker.resetPhase(at: time)
        }
    }

    public func sample(at time: SignalTime) -> SignalSample<TempoState> {
        lock.withLock {
            let visual = offset.adjustedTime(time)
            var state = TempoState()
            guard let reading = rawBeat(at: visual) else { return SignalSample(state, at: time) }
            let beat = reading.beat - downbeat
            let barIndex = Int(floor(beat / Double(TempoGrid.beatsPerBar)))
            state.source = reading.source
            state.bpm = reading.bpm
            state.peerCount = reading.peers
            state.beat = beat
            state.beatPhase = beat - floor(beat)
            state.barPhase = beat / Double(TempoGrid.beatsPerBar) - floor(beat / Double(TempoGrid.beatsPerBar))
            state.beatInBar = Int(floor(beat)) - barIndex * TempoGrid.beatsPerBar + 1
            state.bar = barIndex + 1
            state.phraseLengthBars = phraseBars
            state.phrase = Int(floor(Double(barIndex) / Double(phraseBars))) + 1
            state.barInPhrase = barIndex - (state.phrase - 1) * phraseBars + 1
            state.lastBeatTime = reading.last
            state.nextBeatTime = reading.next
            return SignalSample(state, at: time)
        }
    }

    private struct Reading {
        let source: TempoState.Source
        let bpm: Double
        let beat: Double
        let peers: Int
        let last: SignalTime?
        let next: SignalTime?
    }

    /// Caller holds the lock.
    private func rawBeat(at time: SignalTime) -> Reading? {
        if let link, let reading = link.read(at: time), reading.peerCount > 0 {
            return Reading(source: .link, bpm: reading.bpm, beat: reading.beat, peers: reading.peerCount,
                           last: reading.lastBeatTime, next: reading.nextBeatTime)
        }
        if let timeline = tracker.active(at: time) {
            return reading(.auto, timeline, at: time)
        }
        if let timeline = taps.timeline {
            return reading(.tap, timeline, at: time)
        }
        return nil
    }

    private func reading(_ source: TempoState.Source, _ timeline: BeatTimeline, at time: SignalTime) -> Reading {
        let beat = timeline.beat(at: time)
        return Reading(source: source, bpm: timeline.bpm, beat: beat, peers: 0,
                       last: timeline.time(of: floor(beat)), next: timeline.time(of: floor(beat) + 1))
    }
}
