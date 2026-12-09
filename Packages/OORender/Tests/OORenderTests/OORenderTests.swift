import Metal
import OOCore
@testable import OORender
import Testing

@Test func foundationContract() {
    #expect(RenderFormat.programPixelFormat == .bgra8Unorm)
}

@Test func pulseReadsPublishedKick() {
    let bus = SignalBus()
    let scene = PulseScene()
    let start = SignalTime(nanoseconds: 0)
    scene.update(context: FrameContext(signals: bus.snapshot(), time: start))
    let idle = scene.clearColor

    var audio = AudioFeatures()
    audio.kick = 1
    let peak = SignalTime(nanoseconds: 250_000_000)
    bus.publish(audio: SignalSample(audio, at: peak))
    scene.update(context: FrameContext(signals: bus.snapshot(), time: peak))

    #expect(scene.clearColor.red > idle.red)
    #expect(scene.clearColor.green > idle.green)
    #expect(scene.clearColor.blue > idle.blue)
    #expect(scene.clearColor.alpha == 1)
}
