import Foundation
import OOCore

public struct ShowFrame: Equatable, Sendable {
    public var blackout: Float
    public var fadeStyle: FadeStyle
    public var strobe: Bool
    public var flashWhite: Bool
    public var logoFlash: Bool
    public var invert: Bool
    public var freezeFrame: Bool
    public var kickBoost: Bool
    public var dropBurst: Float
}

public struct ShowEvents: Sendable {
    public enum StrobeRate: Double, CaseIterable, Sendable {
        case quarter = 1, eighth = 0.5, sixteenth = 0.25, thirtySecond = 0.125
    }

    public var strobeRate: StrobeRate = .sixteenth
    public var blackoutFadeSeconds: Double = 0.25

    private enum Effect: Hashable {
        case blackout, strobe, white, logo, invert, freeze, kickBoost
    }

    private struct Fade: Sendable {
        let start: SignalTime
        let from: Float
        let to: Float
        let duration: Double

        func value(at time: SignalTime) -> Float {
            guard duration > 0 else { return to }
            let t = Float(min(1, max(0, (time.seconds - start.seconds) / duration)))
            return from + (to - from) * t
        }
    }

    private var held: [Effect: Int] = [:]
    private var latched: Set<Effect> = []
    private var fade: Fade?
    private var fadeStyle: FadeStyle = .fade
    private var dropAt: SignalTime?

    public init() {}

    /// Triggered inputs latch a show effect. Press/release inputs hold it.
    @discardableResult
    public mutating func handle(_ action: Action, phase: ActionPhase, at time: SignalTime) -> Bool {
        let effect: Effect
        switch action {
        case .blackout(let style):
            fadeStyle = style
            effect = .blackout
        case .strobe: effect = .strobe
        case .flashWhite: effect = .white
        case .logoFlash: effect = .logo
        case .invert: effect = .invert
        case .freezeFrame: effect = .freeze
        case .kickBoost: effect = .kickBoost
        case .drop:
            if phase != .released { dropAt = time }
            return true
        case .panic:
            if phase != .released {
                held.removeAll()
                latched.removeAll()
                dropAt = nil
                fadeStyle = .fade
                fade = Fade(start: time, from: 1, to: 0, duration: 1)
            }
            return true
        default:
            return false
        }

        let wasActive = active(effect)
        switch phase {
        case .triggered:
            if !latched.insert(effect).inserted { latched.remove(effect) }
        case .pressed: held[effect, default: 0] += 1
        case .released:
            if let count = held[effect] { held[effect] = count > 1 ? count - 1 : nil }
        }
        if effect == .blackout, wasActive != active(effect) {
            let duration = blackoutFadeSeconds.isFinite ? max(0, blackoutFadeSeconds) : 0
            fade = Fade(start: time, from: fade?.value(at: time) ?? 0, to: active(effect) ? 1 : 0, duration: duration)
        }
        return true
    }

    public func frame(at time: SignalTime, tempo: SignalSample<TempoState>? = nil) -> ShowFrame {
        var strobe = false
        if active(.strobe), let tempo, tempo.value.source != .unavailable,
           tempo.value.bpm.isFinite, tempo.value.bpm > 0 {
            let beat = tempo.value.beat + (time.seconds - tempo.timestamp.seconds) * tempo.value.bpm / 60
            // At high BPM skip subdivisions so this source requests at most 3 pulses per second.
            let step = strobeRate.rawValue * max(1, ceil(tempo.value.bpm / (180 * strobeRate.rawValue)))
            let phase = beat / step
            strobe = phase.isFinite && phase - floor(phase) < 0.25
        }
        let burst: Float
        if let dropAt, dropAt <= time { burst = Float(max(0, 1 - (time.seconds - dropAt.seconds) / 0.35)) }
        else { burst = 0 }
        return ShowFrame(blackout: fade?.value(at: time) ?? 0, fadeStyle: fadeStyle, strobe: strobe,
                         flashWhite: active(.white), logoFlash: active(.logo), invert: active(.invert),
                         freezeFrame: active(.freeze), kickBoost: active(.kickBoost), dropBurst: burst)
    }

    private func active(_ effect: Effect) -> Bool { held[effect] != nil || latched.contains(effect) }
}
