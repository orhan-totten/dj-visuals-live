import OOCore

public enum ActionPhase: Equatable, Sendable {
    case triggered, pressed, released
}

public protocol ControlRouter {
    func dispatch(_ action: Action, phase: ActionPhase, at time: SignalTime)
    func beginMIDILearn(for action: Action)
    func beginMIDILearn(for parameter: ParamID)
}

public enum PresetBank {
    public static let count = 8
    public static let padsPerBank = 16
    public static let slotCount = count * padsPerBank
}
