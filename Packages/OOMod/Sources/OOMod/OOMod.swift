import OOCore

public protocol ModEngine {
    func evaluate(base: [ParamID: ParamValue], slots: [ParamID: [ModSlot]],
                  signals: SignalSnapshot, at time: SignalTime) -> [ParamID: ParamValue]
}

public enum Modulation {
    public static let maxSlotsPerParam = 4
}
