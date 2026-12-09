import OOCore

public struct KeyModifiers: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Self(rawValue: 1 << 0)
    public static let command = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let control = Self(rawValue: 1 << 3)
}

public struct KeyboardMap: Sendable {
    public enum Event: Equatable, Sendable {
        case action(Action, ActionPhase)
        case exitFullscreen
        case fullscreen
    }

    public enum Key: Equatable, Sendable {
        case character(Character), left, right, tab, enter, space, escape, doubleClick
    }

    public enum Window: Sendable { case control, output }

    private var lastEscape: SignalTime?
    public init() {}

    public mutating func route(_ key: Key, modifiers: KeyModifiers = [], pressed: Bool = true,
                               isRepeat: Bool = false, window: Window = .control, at time: SignalTime) -> Event? {
        guard !isRepeat else { return nil }
        if window == .output {
            guard pressed, modifiers.isEmpty else { return nil }
            switch key {
            case .escape: return .exitFullscreen
            case .character("f"), .character("F"), .doubleClick: return .fullscreen
            default: return nil
            }
        }

        if case .character(let character) = key {
            let letter = character.lowercased()
            if pressed, modifiers == .command, letter == "p" { return .action(.togglePerformanceMode, .triggered) }
            if pressed, modifiers == .shift, letter == "t" { return .action(.downbeatReset, .triggered) }
        }
        guard modifiers.isEmpty else { return nil }

        let phase: ActionPhase = pressed ? .pressed : .released
        if key == .space { return .action(.strobe, phase) }
        if key == .character("f") || key == .character("F") { return .action(.flashWhite, phase) }
        guard pressed else { return nil }

        let action: Action?
        switch key {
        case .left: action = .previousScene
        case .right: action = .nextScene
        case .tab: action = .showSceneBrowser
        case .enter: action = .takePreview
        case .escape:
            if let lastEscape, time >= lastEscape, time.nanoseconds - lastEscape.nanoseconds <= 400_000_000 {
                self.lastEscape = nil
                action = .panic
            } else {
                lastEscape = time
                action = .closeBrowserOrCard
            }
        case .character(let character):
            action = Self.characterActions[character.lowercased()]
        default: action = nil
        }
        return action.map { .action($0, .triggered) }
    }

    private static let characterActions: [String: Action] = {
        var actions: [String: Action] = [
            "q": .showPresetBrowser, "p": .showPalette, "g": .toggleInspector, "x": .shuffle,
            "n": .rollScene, "l": .rollLook, "b": .swapAB, "u": .undoLook, "t": .tapTempo,
            "k": .blackout(.fade), "o": .toggleOutput, "c": .nextCamera, "]": .nextTextLine,
            "[": .previousTextLine, "r": .toggleRecording, "s": .saveStill, "d": .toggleDebugOverlay,
        ]
        for digit in 1...9 { actions[String(digit)] = .pad(digit) }
        actions["0"] = .pad(10)
        return actions
    }()
}
