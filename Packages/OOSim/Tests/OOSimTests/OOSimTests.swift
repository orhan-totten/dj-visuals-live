import OOCore
import OOSim
import Testing

@Test func foundationContract() {
    let cue = SimulatorCue(seconds: 32, crossfader: 0.5)
    #expect(cue.seconds == 32)
    #expect(cue.crossfader == 0.5)
}

@Test func simulatedKickPeaksTwicePerSecond() {
    let simulator = PulseSimulator(start: SignalTime(nanoseconds: 1_000_000_000))
    let first = simulator.sample(at: SignalTime(nanoseconds: 1_000_000_000))
    let trough = simulator.sample(at: SignalTime(nanoseconds: 1_250_000_000))
    let next = simulator.sample(at: SignalTime(nanoseconds: 1_500_000_000))
    #expect(first.value.kick == 1)
    #expect(trough.value.kick == 0)
    #expect(next.value.kick == 1)
    #expect(next.timestamp.nanoseconds == 1_500_000_000)
}
