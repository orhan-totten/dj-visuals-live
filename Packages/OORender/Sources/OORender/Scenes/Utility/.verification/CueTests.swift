import OOCore
@testable import OORender
import Testing

@Test func strobeCapsEveryRollingSecondAtTheSixteenthNoteSetting() {
    var gate = StrobeGate()
    var prior: Float = 0
    var rises: [Double] = []
    for frame in 0..<720 {
        let ns = UInt64(frame) * 1_000_000_000 / 120
        let time = SignalTime(nanoseconds: ns)
        let level = gate.level(time: time, beat: time.seconds * 128 / 60, bpm: 128,
                               division: 4, width: 0.7, kick: frame.isMultiple(of: 2) ? 1 : 0)
        if level > prior {
            rises.append(time.seconds)
            #expect(rises.filter { time.seconds - $0 < 1 }.count <= 3)
        }
        prior = level
    }
    #expect(rises.count >= 14)
}

@Test func freshKickMovesPowerOnceAndDecays() {
    let now = SignalTime(nanoseconds: 10_000_000_000)
    let event = SignalSample(SignalEvent(.kick, strength: 0.9), at: now)
    let signals = SignalSnapshot(event: event)
    var state = W4bSceneState()
    state.update(FrameContext(signals: signals, time: now), descriptor: SolidScene.descriptor)
    let first = state.frame
    #expect(state.kickHit == 0.9)
    #expect(first.detail.w != 0)
    state.update(FrameContext(signals: signals, time: SignalTime(nanoseconds: now.nanoseconds + 16_000_000)),
                 descriptor: SolidScene.descriptor)
    #expect(state.kickHit == 0)
    #expect(state.frame.detail.w == first.detail.w)
    #expect(state.frame.audio.x < first.audio.x)
}
