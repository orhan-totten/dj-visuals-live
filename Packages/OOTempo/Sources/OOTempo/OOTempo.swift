import OOCore

public protocol TempoClock {
    func sample(at time: SignalTime) -> SignalSample<TempoState>
    func tap(at time: SignalTime)
    func resetDownbeat(at time: SignalTime)
}

public enum TempoGrid {
    public static let beatsPerBar = 4
}
