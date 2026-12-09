import OOCore
import OOMod

/// Run the router and its PerformanceController on the same serialized owner.
public final class LiveControlRouter: ControlRouter {
    public let performance: PerformanceController
    public var midi = MIDIInputRouter()
    public var gamepad = GamepadRouter()
    /// Additional continuous parameters registered by the FX, layer, and overlay inspector.
    public var parameters: [ParamID: Param] = [:]
    public var readParameter: ((ParamID) -> Float?)?
    /// Return true when the owning subsystem handled the physical value.
    public var writeParameter: ((ParamID, Float, SignalTime) -> Bool)?

    private var keyboard = KeyboardMap()

    public init(performance: PerformanceController) { self.performance = performance }

    public var modulationValues: [String: Float] {
        midi.modulationValues.merging(gamepad.modulationValues) { _, gamepad in gamepad }
    }

    public func dispatch(_ action: Action, phase: ActionPhase, at time: SignalTime) {
        performance.dispatch(action, phase: phase, at: time)
    }

    public func beginMIDILearn(for action: Action) {
        midi.learning = .init(target: .action(action))
    }

    public func beginMIDILearn(for parameter: ParamID) {
        midi.learning = .init(target: .parameter(parameter))
    }

    public func receiveMIDI(_ bytes: [UInt8], from device: String, at time: SignalTime) {
        var input = midi
        let commands = input.receive(bytes, from: device, current: currentPosition)
        midi = input
        apply(commands, at: time)
    }

    public func receiveMIDI(_ input: CoreMIDIInput.Input) {
        receiveMIDI(input.bytes, from: input.deviceKey, at: input.time)
    }

    public func disconnectMIDI(_ device: String, at time: SignalTime) {
        apply(midi.releaseDevice(device), at: time)
    }

    public func setMIDIMapping(_ mapping: MIDIMapping?, for device: String, at time: SignalTime) {
        apply(midi.setMapping(mapping, for: device), at: time)
    }

    public func receiveGamepad(_ input: GamepadInput, from device: UInt64, at time: SignalTime) {
        if input == .disconnected {
            apply(gamepad.disconnect(device), at: time)
        } else if let command = gamepad.receive(input, from: device) {
            apply([command], at: time)
        }
    }

    @discardableResult
    public func receiveKey(_ key: KeyboardMap.Key, modifiers: KeyModifiers = [], pressed: Bool = true,
                           isRepeat: Bool = false, window: KeyboardMap.Window = .control, at time: SignalTime) -> KeyboardMap.Event? {
        let event = keyboard.route(key, modifiers: modifiers, pressed: pressed, isRepeat: isRepeat, window: window, at: time)
        if case .action(let action, let phase) = event { dispatch(action, phase: phase, at: time) }
        return event
    }

    private func parameter(_ id: ParamID) -> Param {
        let scene = (performance.liveEdit ? performance.program : performance.preview).look.scene.sceneID
        return parameters[id] ?? performance.randomizer.scenes.first(where: { $0.id == scene })?.params.first { $0.id == id }
            ?? Modulation.macros.first { $0.id == id }
            ?? Param(id: id, name: id.rawValue, default: 0, min: 0, max: 1)
    }

    private func currentPosition(_ id: ParamID) -> Float {
        let descriptor = parameter(id)
        let look = (performance.liveEdit ? performance.program : performance.preview).look
        let value: Float
        if let custom = readParameter?(id) { value = custom }
        else if case .scalar(let scalar) = look.scene.params[id] { value = scalar }
        else { value = descriptor.default }
        return Modulation.controlPosition(value, for: descriptor)
    }

    private func apply(_ commands: [ControlCommand], at time: SignalTime) {
        for command in commands {
            switch command {
            case .action(let action, let phase): dispatch(action, phase: phase, at: time)
            case .parameter(let id, let position):
                let value = Modulation.parameterValue(position, for: parameter(id))
                if writeParameter?(id, value, time) != true { performance.setParameter(id, value: value, at: time) }
            case .presetSlot(let slot): performance.loadSlot(slot, at: time)
            case .bankStep(let step):
                let offset = step % PresetBank.count
                let bank = (performance.currentBank - 1 + offset + PresetBank.count) % PresetBank.count + 1
                performance.selectBank(bank)
            }
        }
    }
}
