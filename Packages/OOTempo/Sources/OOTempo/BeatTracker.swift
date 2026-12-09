import Foundation
import OOCore

struct BeatTimeline {
    var anchor: SignalTime
    var anchorBeat: Double
    var period: Double

    var bpm: Double { 60 / period }

    func beat(at time: SignalTime) -> Double { anchorBeat + (time.seconds - anchor.seconds) / period }

    func time(of beat: Double) -> SignalTime { anchor.offset(seconds: (beat - anchorBeat) * period) }

    mutating func resetPhase(at time: SignalTime) {
        anchorBeat = beat(at: time).rounded()
        anchor = time
    }
}

/// Autocorrelation of a sparse, velocity-weighted kick impulse train, followed by a beat PLL.
struct BeatTracker {
    private static let lagBinSeconds = 0.002
    private static let minLag = 143
    private static let maxLag = 500

    private struct Onset {
        let time: SignalTime
        let velocity: Double
    }

    private struct Lag {
        var score = 0.0
        var sum = 0.0
        var count = 0
    }

    private var onsets: [Onset] = []
    private var lags = [Lag](repeating: Lag(), count: maxLag + 4)
    private var timeline: BeatTimeline?
    private var candidatePeriod: Double?
    private var candidateVotes = 0

    init() { onsets.reserveCapacity(64) }

    mutating func observe(_ event: SignalSample<SignalEvent>) {
        let time = event.timestamp
        if let last = onsets.last {
            let gap = time.seconds - last.time.seconds
            guard gap >= 0.08 else { return }
            if gap > 12 {
                onsets.removeAll(keepingCapacity: true)
                timeline = nil
                candidatePeriod = nil
                candidateVotes = 0
            }
        }
        if onsets.count == 64 { onsets.removeFirst() }
        let velocity = Double(event.value.strength)
        onsets.append(Onset(time: time, velocity: velocity.isFinite ? max(0.1, min(1, velocity)) : 0.1))
        guard let estimate = estimatePeriod(at: time), let first = onsets.first else { return }

        guard var clock = timeline else {
            timeline = BeatTimeline(anchor: time,
                                    anchorBeat: ((time.seconds - first.time.seconds) / estimate).rounded(),
                                    period: estimate)
            return
        }

        let beat = clock.beat(at: time)
        let shift = abs(estimate - clock.period) / clock.period
        if shift > 0.10 {
            let consistent = candidatePeriod.map { abs(estimate - $0) / $0 < 0.035 } ?? false
            candidateVotes = consistent ? candidateVotes + 1 : 1
            candidatePeriod = estimate
            guard candidateVotes >= 3 else { return }
            timeline = BeatTimeline(anchor: time, anchorBeat: beat.rounded(), period: estimate)
            candidatePeriod = nil
            candidateVotes = 0
            return
        }

        candidatePeriod = nil
        candidateVotes = 0
        let phaseError = beat - beat.rounded()
        let correction = abs(phaseError) < 0.22 ? phaseError * 0.32 : 0
        clock.anchor = time
        clock.anchorBeat = beat - correction
        clock.period += 0.24 * (estimate - clock.period)
        timeline = clock
    }

    func active(at time: SignalTime) -> BeatTimeline? {
        guard let timeline, let last = onsets.last,
              time.seconds - last.time.seconds <= max(12, 16 * timeline.period) else { return nil }
        return timeline
    }

    mutating func resetPhase(at time: SignalTime) { timeline?.resetPhase(at: time) }

    private mutating func estimatePeriod(at time: SignalTime) -> Double? {
        guard onsets.count >= 4 else { return nil }
        for index in lags.indices { lags[index] = Lag() }
        for index in onsets.indices.reversed() {
            let newer = onsets[index]
            let age = time.seconds - newer.time.seconds
            guard age <= 12 else { break }
            let freshness = 1 - age / 14
            for prior in onsets.prefix(index).reversed() {
                let interval = newer.time.seconds - prior.time.seconds
                let bin = Int((interval / Self.lagBinSeconds).rounded())
                if bin > Self.maxLag { break }
                if bin < Self.minLag { continue }
                let weight = sqrt(newer.velocity * prior.velocity) * freshness
                lags[bin].score += weight
                lags[bin].sum += interval * weight
                lags[bin].count += 1
            }
        }
        var best = Lag()
        var bestScore = 0.0
        for bin in Self.minLag...Self.maxLag {
            var cluster = Lag()
            for lag in lags[(bin - 2)...(bin + 2)] {
                cluster.score += lag.score
                cluster.sum += lag.sum
                cluster.count += lag.count
            }
            guard cluster.count >= 3 else { continue }
            // Prefer the fundamental when its multiples have comparable evidence.
            let score = cluster.score * (1 - 0.16 * Double(bin - Self.minLag) / Double(Self.maxLag - Self.minLag))
            if score > bestScore {
                bestScore = score
                best = cluster
            }
        }
        return bestScore > 0.25 ? best.sum / best.score : nil
    }
}

struct TapBeatClock {
    private var taps: [SignalTime] = []
    private(set) var timeline: BeatTimeline?

    mutating func tap(at time: SignalTime) {
        if let last = taps.last {
            guard time > last else { return }
            if !(0.25...1.5).contains(time.seconds - last.seconds) { taps.removeAll(keepingCapacity: true) }
        }
        taps.append(time)
        if taps.count > 5 { taps.removeFirst() }
        let intervals = zip(taps.dropFirst(), taps).map { $0.seconds - $1.seconds }.sorted()
        guard !intervals.isEmpty else {
            timeline?.resetPhase(at: time)
            return
        }
        let period = (intervals[intervals.count / 2] + intervals[(intervals.count - 1) / 2]) / 2
        timeline = BeatTimeline(anchor: time, anchorBeat: timeline?.beat(at: time).rounded() ?? 0, period: period)
    }

    mutating func resetPhase(at time: SignalTime) { timeline?.resetPhase(at: time) }
}
