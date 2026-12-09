import Foundation

public enum MediaLoopMode: Codable, Sendable {
    case loop
    case pingPong
    case playOnceHold
}

public enum MediaPlaybackSpeed: Codable, Sendable {
    case free(Double)
    case beatSynced(bars: Int)
}

public struct MediaPlaybackClock: Sendable {
    public let duration: Double
    public let loopMode: MediaLoopMode
    public let speed: MediaPlaybackSpeed
    public let retriggerCue: Double?

    private var elapsedMedia = 0.0
    private var previousHost: Double?
    private var previousBeat: Double?

    public init(duration: Double, loopMode: MediaLoopMode = .loop, speed: MediaPlaybackSpeed = .free(1),
                retriggerCue: Double? = nil) {
        self.duration = duration.isFinite && duration > 0 ? duration : 1
        self.loopMode = loopMode
        self.speed = speed
        self.retriggerCue = retriggerCue
    }

    /// Beat is the continuous musical position in 4/4. Supply one retrigger pulse per kick or drop.
    public mutating func advance(hostSeconds: Double, beat: Double? = nil, bpm: Double = 120,
                                 retrigger: Bool = false) -> Double {
        guard hostSeconds.isFinite else { return position }
        let validBeat = beat.flatMap { $0.isFinite ? $0 : nil }
        let delta = previousHost.map { max(0, hostSeconds - $0) } ?? 0
        let tempo = bpm.isFinite && bpm > 0 ? bpm : 120
        switch speed {
        case .free(let multiplier):
            elapsedMedia += delta * (multiplier.isFinite ? min(4, max(0.25, multiplier)) : 1)
        case .beatSynced(let bars):
            let beatsPerLoop = Double(max(1, bars)) * 4
            if previousHost == nil, let validBeat {
                elapsedMedia = positiveRemainder(validBeat, period: beatsPerLoop) / beatsPerLoop * duration
            } else {
                let beatDelta = if let validBeat, let previousBeat, validBeat >= previousBeat {
                    validBeat - previousBeat
                } else {
                    delta * tempo / 60
                }
                elapsedMedia += beatDelta * duration / beatsPerLoop
            }
        }
        previousHost = hostSeconds
        previousBeat = validBeat
        if retrigger, let cue = retriggerCue, cue.isFinite {
            elapsedMedia = max(0, min(duration.nextDown, cue))
        }

        // Bound the accumulator for long sets and hold or wrap exactly at the edges.
        switch loopMode {
        case .loop: elapsedMedia = positiveRemainder(elapsedMedia, period: duration)
        case .pingPong: elapsedMedia = positiveRemainder(elapsedMedia, period: 2 * duration)
        case .playOnceHold: elapsedMedia = min(duration, elapsedMedia)
        }
        return position
    }

    private var position: Double {
        let time = loopMode == .pingPong && elapsedMedia > duration ? 2 * duration - elapsedMedia : elapsedMedia
        return max(0, min(duration.nextDown, time))
    }

    private func positiveRemainder(_ value: Double, period: Double) -> Double {
        guard value.isFinite else { return 0 }
        let remainder = value.truncatingRemainder(dividingBy: period)
        return remainder < 0 ? remainder + period : remainder
    }
}
