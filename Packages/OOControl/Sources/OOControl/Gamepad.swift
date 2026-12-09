import Foundation
import GameController
import OOCore
import OOMod

public enum GamepadAxis: String, CaseIterable, Codable, Sendable {
    case leftX, leftY, rightX, rightY
}

public enum GamepadButton: String, CaseIterable, Codable, Sendable {
    case a, b, x, y, leftShoulder, rightShoulder, leftTrigger, rightTrigger
    case up, down, left, right, menu, options, home, leftStick, rightStick
}

public enum GamepadInput: Equatable, Sendable {
    case axis(GamepadAxis, Float)
    case button(GamepadButton, pressed: Bool)
    case disconnected
}

public struct GamepadMapping: Equatable, Codable, Sendable {
    public struct Button: Equatable, Codable, Sendable {
        public var target: ControlTarget
        public var latch: Bool

        public init(_ target: ControlTarget, latch: Bool = false) {
            self.target = target
            self.latch = latch
        }
    }

    public var axes: [GamepadAxis: ParamID]
    public var buttons: [GamepadButton: Button]
    public var deadZone: Float

    public init(axes: [GamepadAxis: ParamID] = [:], buttons: [GamepadButton: Button] = [:], deadZone: Float = 0.12) {
        self.axes = axes
        self.buttons = buttons
        self.deadZone = deadZone
    }

    public static let performance = Self(
        axes: [.leftX: .shape, .leftY: .react, .rightX: .chaos, .rightY: .heat],
        buttons: [.a: Button(.action(.takePreview)), .b: Button(.action(.blackout(.fade)), latch: true),
                  .x: Button(.action(.logoFlash)), .y: Button(.action(.drop)),
                  .leftShoulder: Button(.action(.previousLook)), .rightShoulder: Button(.action(.nextLook)),
                  .leftTrigger: Button(.action(.strobe)), .rightTrigger: Button(.action(.kickBoost)),
                  .menu: Button(.action(.panic))]
    )
}

public struct GamepadRouter: Sendable {
    private struct Device: Sendable {
        var down: Set<GamepadButton> = []
        var held: [GamepadButton: ControlTarget] = [:]
    }

    public var mapping: GamepadMapping
    public private(set) var modulationValues: [String: Float] = [:]
    private var devices: [UInt64: Device] = [:]
    private var axisOwners: [GamepadAxis: UInt64] = [:]

    public init(mapping: GamepadMapping = .performance) { self.mapping = mapping }

    public mutating func receive(_ input: GamepadInput, from id: UInt64) -> ControlCommand? {
        switch input {
        case .axis(let axis, let value):
            let deadZone = mapping.deadZone.isFinite ? min(0.95, max(0, mapping.deadZone)) : 0.12
            let raw = value.isFinite ? min(1, max(-1, value)) : 0
            let magnitude = max(0, (abs(raw) - deadZone) / (1 - deadZone))
            let unit = (1 + (raw < 0 ? -magnitude : magnitude)) * 0.5
            axisOwners[axis] = id
            modulationValues[ModSource.gameAxis(axis.rawValue).id] = unit
            modulationValues[ModSource.gameAxis("\(id).\(axis.rawValue)").id] = unit
            return mapping.axes[axis].map { .parameter($0, unit) }
        case .button(let button, let pressed):
            var state = devices.removeValue(forKey: id) ?? Device()
            defer { devices[id] = state }
            if pressed, state.down.insert(button).inserted, let binding = mapping.buttons[button] {
                if !binding.latch { state.held[button] = binding.target }
                return ControlCommand.activation(binding.target, phase: binding.latch ? .triggered : .pressed)
            }
            if !pressed, state.down.remove(button) != nil, let target = state.held.removeValue(forKey: button) {
                return ControlCommand.activation(target, phase: .released)
            }
            return nil
        case .disconnected:
            return nil  // Use disconnect to deliver every held button release in one batch.
        }
    }

    public mutating func disconnect(_ id: UInt64) -> [ControlCommand] {
        for axis in GamepadAxis.allCases {
            if axisOwners[axis] == id {
                modulationValues[ModSource.gameAxis(axis.rawValue).id] = 0.5
                axisOwners[axis] = nil
            }
            modulationValues[ModSource.gameAxis("\(id).\(axis.rawValue)").id] = nil
        }
        return devices.removeValue(forKey: id)?.held.values.compactMap {
            ControlCommand.activation($0, phase: .released)
        } ?? []
    }
}

/// GameController reports Xbox, PlayStation, and Switch gamepads through GCExtendedGamepad.
/// Callbacks can run on the configured GameController queue. Deliver the samples to the control owner.
public final class GameControllerInput {
    private var observers: [any NSObjectProtocol] = []
    private let receive: @Sendable (UInt64, GamepadInput, SignalTime) -> Void

    public init(receive: @escaping @Sendable (UInt64, GamepadInput, SignalTime) -> Void) {
        self.receive = receive
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: nil) { @Sendable note in
            if let controller = note.object as? GCController { Self.attach(controller, receive: receive) }
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: nil) { @Sendable note in
            if let controller = note.object as? GCController {
                Self.clear(controller)
                receive(Self.id(controller), .disconnected, .now)
            }
        })
        for controller in GCController.controllers() { Self.attach(controller, receive: receive) }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for controller in GCController.controllers() { Self.clear(controller) }
    }

    private static func id(_ controller: GCController) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(controller)))
    }

    private static func attach(_ controller: GCController, receive: @escaping @Sendable (UInt64, GamepadInput, SignalTime) -> Void) {
        guard let profile = controller.extendedGamepad else { return }
        let device = id(controller)
        profile.leftThumbstick.valueChangedHandler = { @Sendable _, x, y in
            let time = SignalTime.now
            receive(device, .axis(.leftX, x), time)
            receive(device, .axis(.leftY, y), time)
        }
        profile.rightThumbstick.valueChangedHandler = { @Sendable _, x, y in
            let time = SignalTime.now
            receive(device, .axis(.rightX, x), time)
            receive(device, .axis(.rightY, y), time)
        }
        for (input, button) in buttons(profile) {
            input?.pressedChangedHandler = { @Sendable _, _, pressed in
                receive(device, .button(button, pressed: pressed), .now)
            }
        }
    }

    private static func clear(_ controller: GCController) {
        guard let profile = controller.extendedGamepad else { return }
        profile.leftThumbstick.valueChangedHandler = nil
        profile.rightThumbstick.valueChangedHandler = nil
        for (input, _) in buttons(profile) { input?.pressedChangedHandler = nil }
    }

    private static func buttons(_ p: GCExtendedGamepad) -> [(GCControllerButtonInput?, GamepadButton)] {
        [(p.buttonA, .a), (p.buttonB, .b), (p.buttonX, .x), (p.buttonY, .y),
         (p.leftShoulder, .leftShoulder), (p.rightShoulder, .rightShoulder),
         (p.leftTrigger, .leftTrigger), (p.rightTrigger, .rightTrigger),
         (p.dpad.up, .up), (p.dpad.down, .down), (p.dpad.left, .left), (p.dpad.right, .right),
         (p.buttonMenu, .menu), (p.buttonOptions, .options), (p.buttonHome, .home),
         (p.leftThumbstickButton, .leftStick), (p.rightThumbstickButton, .rightStick)]
    }
}
