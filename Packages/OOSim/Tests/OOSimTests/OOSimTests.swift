import OOSim
import Testing

@Test func foundationContract() {
    let cue = SimulatorCue(seconds: 32, crossfader: 0.5)
    #expect(cue.seconds == 32)
    #expect(cue.crossfader == 0.5)
}
