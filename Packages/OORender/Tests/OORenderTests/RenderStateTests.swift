import Foundation
import OOCore
@testable import OORender
import Testing

private func time(_ seconds: Double) -> SignalTime {
    SignalTime(nanoseconds: UInt64((seconds * 1_000_000_000).rounded()))
}

@Test func paletteCatalogAndInterruptedCrossfade() {
    #expect(RenderPalette.builtIns.count == 24)
    #expect(Set(RenderPalette.builtIns.map(\.id)).count == 24)
    #expect(RenderPalette.builtIns.allSatisfy { $0.colors.count == 5 })

    let black = PaletteColor(red: 0, green: 0, blue: 0)
    let white = PaletteColor(red: 1, green: 1, blue: 1)
    var fade = PaletteFade()
    #expect(fade.colors(for: [black], at: time(0)) == Array(repeating: black, count: 5))
    #expect(fade.colors(for: [white], at: time(1))[2].red == 0)
    #expect(fade.colors(for: [white], at: time(1.25))[2].red == 0.5)
    #expect(fade.colors(for: [black], at: time(1.25))[2].red == 0.5)
    #expect(fade.colors(for: [black], at: time(1.5))[2].red == 0.25)
    #expect(fade.colors(for: [black], at: time(1.75))[2].red == 0)
}

@Test func governorDegradesScaleBeforeParticlesAndRecoversInReverse() {
    var governor = RenderPerformanceGovernor()
    for seconds in 0...10 {
        if seconds == 1 { #expect(governor.quality.scale == 1) }
        if seconds == 3 { #expect(governor.quality.scale == 0.875) }
        if seconds == 9 {
            #expect(governor.quality.scale == 0.5)
            #expect(governor.quality.particleScale == 1)
        }
        governor.observe(frameSeconds: 1 / 40, at: time(Double(seconds)))
    }
    #expect(governor.quality.particleScale == 0.75)
    for i in 1...600 {
        governor.observe(frameSeconds: 1 / 70, at: time(10 + Double(i) / 60))
    }
    #expect(governor.quality.particleScale == 1)
    #expect(governor.quality.scale == 0.5)
    governor.enabled = false
    governor.observe(frameSeconds: 1 / 60, at: time(25))
    #expect(governor.quality.scale == 1)
}

@Test func watchdogTimesOutBlockedEncodingAndUnsuccessfulSubmissions() {
    var heartbeat = RenderHeartbeat(at: time(0))
    #expect(!heartbeat.hasStalled(at: time(0.5)))
    #expect(heartbeat.hasStalled(at: time(0.501)))
    heartbeat.pulse(at: time(1))
    let started = heartbeat.begin(at: time(1))
    #expect(started)
    let duplicate = heartbeat.begin(at: time(1.1))
    #expect(!duplicate)
    heartbeat.pulse(at: time(1.501))
    #expect(heartbeat.hasStalled(at: time(1.501)))
    heartbeat.finish(at: time(1.501), succeeded: false)
    let restartRequired = !heartbeat.begin(at: time(1.502))
    #expect(restartRequired)
    heartbeat.pulse(at: time(2.002))
    #expect(heartbeat.hasStalled(at: time(2.002)))
    heartbeat = RenderHeartbeat(at: time(2.002))
    let restarted = heartbeat.begin(at: time(2.002))
    #expect(restarted)
    heartbeat.finish(at: time(2.003), succeeded: true)
    #expect(!heartbeat.hasStalled(at: time(2.004)))
}

@Test func transitionDefaultsAndBeatCut() {
    let start = FrameContext(signals: SignalSnapshot(), time: time(0), beat: 3.75)
    let beatCut = BlendProgress(TransitionSettings(.cutOnBeat), sameScene: false, frame: start)
    #expect(beatCut.value(at: FrameContext(signals: SignalSnapshot(), time: time(0.1), beat: 3.95)) == 0)
    #expect(beatCut.value(at: FrameContext(signals: SignalSnapshot(), time: time(0.2), beat: 4.1)) == 1)
    #expect(TransitionSettings().seconds(sameScene: true) == 1.5)
    #expect(TransitionSettings().seconds(sameScene: false) == 3)
    #expect(TransitionSettings(duration: 40).seconds(sameScene: false) == 10)
    #expect(TransitionSettings(duration: -1).seconds(sameScene: false) == 0)
}

@Test func strobeRateResolvesToBeatSubdivisionsAt128BPM() {
    let timeline = OffscreenTimeline(fps: 120, bpm: 128)
    func risingEdges(_ mode: FlashLimitMode) -> [Double] {
        var prior: Float = 0
        var edges: [Double] = []
        for i in 0..<360 {
            let frame = timeline.frame(i)
            let value = Strobe.value(rate: .sixteenth, amount: 1, frame: frame, limiter: mode)
            if value > prior { edges.append(frame.time.seconds) }
            prior = value
        }
        return edges
    }
    let strict = risingEdges(.strict)
    let off = risingEdges(.off)
    #expect(strict.count == 7)
    #expect(off.count == 26)
    for t in strict { #expect(strict.filter { t <= $0 && $0 < t + 1 }.count <= 3) }
}
