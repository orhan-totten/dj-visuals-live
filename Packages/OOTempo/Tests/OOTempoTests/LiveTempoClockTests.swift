import OOCore
import Testing
@testable import OOTempo

private func t(_ seconds: Double) -> SignalTime { SignalTime(nanoseconds: UInt64(seconds * 1e9)) }

@Suite struct LiveTempoClockTests {
    @Test func noSourceReportsUnavailable() {
        let clock = LiveTempoClock(link: nil)
        #expect(clock.sample(at: t(10)).value.source == .unavailable)
    }

    @Test func tapTempoSetsBPMAndDownbeat() {
        let clock = LiveTempoClock(link: nil)
        for i in 0..<5 { clock.tap(at: t(10 + Double(i) * 0.5)) }
        clock.resetDownbeat(at: t(12))
        let state = clock.sample(at: t(12)).value
        #expect(state.source == .tap)
        #expect(abs(state.bpm - 120) < 0.5)
        #expect(state.bar == 1 && state.beatInBar == 1 && state.phrase == 1 && state.barInPhrase == 1)
        // 8 bars of 4 beats at 120 BPM = 16 s later: phrase 2, bar 1 of that phrase.
        let later = clock.sample(at: t(28.01)).value
        #expect(later.bar == 9 && later.phrase == 2 && later.barInPhrase == 1)
        #expect(later.nextBeatTime != nil && later.lastBeatTime != nil)
    }

    @Test func kicksLockTheAutoTracker() {
        let clock = LiveTempoClock(link: nil)
        let period = 60.0 / 124
        for i in 0..<48 {
            clock.observe(SignalSample(SignalEvent(.kick, strength: 0.9), at: t(1 + Double(i) * period)))
        }
        let state = clock.sample(at: t(1 + 48 * period)).value
        #expect(state.source == .auto)
        #expect(abs(state.bpm - 124) < 0.5, "bpm \(state.bpm)")
    }

    @Test func nonKickEventsAreIgnored() {
        let clock = LiveTempoClock(link: nil)
        for i in 0..<48 { clock.observe(SignalSample(SignalEvent(.hat), at: t(1 + Double(i) * 0.5))) }
        #expect(clock.sample(at: t(30)).value.source == .unavailable)
    }

    @Test func phraseLengthAndOffsetApply() {
        let clock = LiveTempoClock(link: nil)
        clock.configure(phraseLength: 16, offset: AVOffset(milliseconds: 200))
        for i in 0..<5 { clock.tap(at: t(10 + Double(i) * 0.5)) }
        clock.resetDownbeat(at: t(12))
        let state = clock.sample(at: t(12)).value
        #expect(state.phraseLengthBars == 16)
        #expect(abs(state.beatPhase - 0.4) < 0.02, "200 ms ahead at 120 BPM is 0.4 beat: \(state.beatPhase)")
    }
}
