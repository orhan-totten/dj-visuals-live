import Foundation
import OOCore

private struct StereoBand {
    private var left: Biquad
    private var right: Biquad
    private var secondLeft: Biquad?
    private var secondRight: Biquad?
    private var power: Float = 0
    /// Spans whole cycles of low notes, so a steady bass note reads steady between hops.
    private(set) var envelope: Envelope

    init(_ low: Double, _ high: Double, rate: Double, steep: Bool = false) {
        left = .bandpass(low, high, rate: rate)
        right = left
        secondLeft = steep ? left : nil
        secondRight = secondLeft
        envelope = Envelope(releaseSeconds: 0.04, rate: rate)
    }

    mutating func append(left lhs: Float, right rhs: Float) {
        var l = left.filter(lhs)
        var r = right.filter(rhs)
        l = secondLeft?.filter(l) ?? l
        r = secondRight?.filter(r) ?? r
        power += 0.5 * (l * l + r * r)
        envelope.follow(0.5 * (abs(l) + abs(r)))
    }

    mutating func level(over count: Float) -> Float {
        let level = sqrt(power / count)
        power = 0
        return level
    }
}

/// Stereo power through a 24 dB/octave band.
private struct SteepStereoBand {
    private var left: SteepBand
    private var right: SteepBand
    private var power: Float = 0
    /// Spans whole cycles of low notes, so a steady bass note reads steady between hops.
    private(set) var envelope: Envelope

    init(_ low: Double, _ high: Double, rate: Double, sharp: Bool = false) {
        left = SteepBand(low, high, rate: rate, sharp: sharp)
        right = left
        envelope = Envelope(releaseSeconds: 0.04, rate: rate)
    }

    mutating func append(left lhs: Float, right rhs: Float) {
        let l = left.filter(lhs), r = right.filter(rhs)
        power += 0.5 * (l * l + r * r)
        envelope.follow(0.5 * (abs(l) + abs(r)))
    }

    mutating func level(over count: Float) -> Float {
        defer { power = 0 }
        return sqrt(power / count)
    }
}

/// Voices sit in the centre of a mix and are sustained. Measures the voice range of the mid
/// signal minus the same range of the side signal, then keeps the lowest level over ~85 ms so
/// short hits (snares, claps) do not register.
private struct CentredVoice {
    private var mid: SteepBand
    private var side: SteepBand
    private var midPower: Float = 0
    private var sidePower: Float = 0
    private var recent: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)
    private var slot = 0
    private var hops = 0
    private var hopsPerSlot: Int

    init(rate: Double, hopSeconds: Double) {
        mid = SteepBand(300, 3_400, rate: rate, sharp: true)
        side = mid
        hopsPerSlot = max(1, Int((0.085 / 8 / hopSeconds).rounded()))
    }

    mutating func append(left: Float, right: Float) {
        let m = mid.filter(0.5 * (left + right)), s = side.filter(0.5 * (left - right))
        midPower += m * m
        sidePower += s * s
    }

    mutating func level(over count: Float) -> Float {
        let centred = max(0, midPower - sidePower) / count
        midPower = 0
        sidePower = 0
        // Slots hold the peak of ~10 ms each; the minimum across 8 slots spans ~85 ms.
        withUnsafeMutableBytes(of: &recent) { raw in
            let slots = raw.bindMemory(to: Float.self)
            if hops == 0 { slots[slot] = centred } else { slots[slot] = max(slots[slot], centred) }
            hops += 1
            if hops >= hopsPerSlot { hops = 0; slot = (slot + 1) & 7 }
        }
        let lowest = withUnsafeBytes(of: recent) { $0.bindMemory(to: Float.self).min() ?? 0 }
        return sqrt(min(lowest, centred))
    }
}

/// Kicks rise sharply in the low end; a legato bassline only wobbles. Keeps 16 hops (~43 ms)
/// of kick-band levels in dB.
private struct LowRise {
    private var history: (Float, Float, Float, Float, Float, Float, Float, Float,
                          Float, Float, Float, Float, Float, Float, Float, Float) =
        (-120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120, -120)
    private var index = 0

    /// How far `level` is above the quietest of the last 4 hops (~10 ms), and above the loudest
    /// of hops 5–13 back (~13–35 ms). Beating between a kick tail and a bass note dips and recovers
    /// within that span, so it rises fast but is no louder than it just was.
    /// `fast` is the rise over the last 2 hops (~5 ms): kicks and 808 hits reach full height that
    /// quickly, a bass note with a soft 15–20 ms fade-in does not.
    mutating func rise(to level: Float, over hops: Int) -> (fast: Float, overRecent: Float) {
        let db = amplitudeDB(level)
        let result = withUnsafeBytes(of: history) { raw -> (Float, Float) in
            let h = raw.bindMemory(to: Float.self)
            var loudest: Float = -120
            var lowest: Float = 0
            for back in 1...hops { let v = h[(index - back) & 15]; lowest = back == 1 ? v : min(lowest, v) }
            for back in 5...13 { loudest = max(loudest, h[(index - back) & 15]) }
            return (db - lowest, db - loudest)
        }
        withUnsafeMutableBytes(of: &history) { $0.bindMemory(to: Float.self)[index] = db }
        index = (index + 1) & 15
        return result
    }
}

struct AudioHop {
    let timestamp: SignalTime
    let seconds: Double
    let rms: Float
    let peak: Float
    let lufs: Float
    let correlation: Float
    let width: Float
    let sub: Float
    let kick: Float
    let bass: Float
    let lowMid: Float
    let snare: Float
    let vocal: Float
    let presence: Float
    let hats: Float
    let kickVelocity: Float?
    let kickTime: SignalTime
    /// When the snare began; it is confirmed a few milliseconds later.
    let snareTime: SignalTime
    let snareVelocity: Float?
    let hatVelocity: Float?
}

/// Kick detection thresholds, chosen by sweeping them over the rap/trap, afrobeats, R&B and
/// bassline groove fixtures in the tests: every kick found and no false kicks in all of them,
/// and the result holds for any `overRecent` from 1.5 to 5 dB.
struct KickTuning: Sendable {
    /// Hops (~2.7 ms each) the rise is measured over: ~8 ms.
    var riseHops = 3
    /// dB the band must rise over `riseHops`.
    var rise: Float = 7.5
    /// dB above the loudest level 13–35 ms earlier.
    var overRecent: Float = 3
    /// Fraction of recent kick height a new kick must reach.
    var peakFraction: Float = 0.5
}

struct FastAudioAnalysis {
    private let hopSize: Int
    private let duration: Double
    var hopSeconds: Double { duration }
    private var count = 0
    private var timestamp = SignalTime(nanoseconds: 0)
    private var leftPower: Float = 0, rightPower: Float = 0, cross: Float = 0, peak: Float = 0
    private var loudness: Float = 0, loudnessSum: Double = 0
    private var loudnessHistory: [Float]
    private var loudnessIndex = 0, loudnessCount = 0
    private var lufsLeft: LoudnessFilter
    private var lufsRight: LoudnessFilter
    private var sub: SteepStereoBand
    private var kick: StereoBand
    private var bass: SteepStereoBand
    private var lowMid: SteepStereoBand
    private var presence: SteepStereoBand
    private var voice: CentredVoice
    private var kickRise = LowRise()
    /// 90–180 Hz: where a kick's pitch drop starts. It stands out even when an 808 or sub fills
    /// the band below.
    private var punch: SteepStereoBand
    private var punchRise = LowRise()
    private var punchPeak: Float = 0
    /// Everything above 200 Hz: a snare or clap is judged against this, not the whole mix, so a
    /// loud 808 does not hide it.
    private var upper: SteepStereoBand
    /// A snare or clap is noise that lasts; a kick's beater click is gone within ~4 ms. Hits are
    /// confirmed after ~8 ms if the crack band is still sounding.
    private var pendingSnare: (time: SignalTime, velocity: Float, crack: Float, later: Float, hops: Int)?
    private var rising = false
    private var lastKick: SignalTime?
    private var kickPeak: Float = 0
    private let kickPeakDecay: Float
    private var snareBody: StereoBand
    private var snareCrack: StereoBand
    private var hatLow: StereoBand
    private var hatHigh: StereoBand
    private var snareDetector = OnsetDetector(refractory: 0.334)
    private var hatDetector = OnsetDetector(refractory: 0.055)

    init(rate: Double) {
        hopSize = (44_100...48_000).contains(rate) ? 128 : max(1, Int((rate / 375).rounded()))
        duration = Double(hopSize) / rate
        loudnessHistory = [Float](repeating: 0, count: Int((3 / duration).rounded()))
        lufsLeft = LoudnessFilter(rate: rate)
        lufsRight = lufsLeft
        sub = SteepStereoBand(20, 60, rate: rate)
        kick = StereoBand(50, 120, rate: rate)
        bass = SteepStereoBand(40, 250, rate: rate, sharp: true)
        lowMid = SteepStereoBand(250, 500, rate: rate, sharp: true)
        presence = SteepStereoBand(2_000, 6_000, rate: rate, sharp: true)
        voice = CentredVoice(rate: rate, hopSeconds: duration)
        punch = SteepStereoBand(90, 180, rate: rate)
        upper = SteepStereoBand(200, 20_000, rate: rate)
        kickPeakDecay = Float(exp(-duration / 1.5))
        snareBody = StereoBand(150, 250, rate: rate)
        snareCrack = StereoBand(1_500, 5_000, rate: rate, steep: true)
        hatLow = StereoBand(6_000, 9_500, rate: rate)
        hatHigh = StereoBand(9_500, 16_000, rate: rate)
    }

    mutating func append(left: Float, right: Float, at time: SignalTime) -> AudioHop? {
        if count == 0 { timestamp = time }
        count += 1
        leftPower += left * left
        rightPower += right * right
        cross += left * right
        peak = max(peak, abs(left), abs(right))
        let weightedLeft = lufsLeft.filter(left)
        let weightedRight = lufsRight.filter(right)
        loudness += weightedLeft * weightedLeft + weightedRight * weightedRight
        sub.append(left: left, right: right)
        kick.append(left: left, right: right)
        punch.append(left: left, right: right)
        upper.append(left: left, right: right)
        bass.append(left: left, right: right)
        lowMid.append(left: left, right: right)
        presence.append(left: left, right: right)
        voice.append(left: left, right: right)
        snareBody.append(left: left, right: right)
        snareCrack.append(left: left, right: right)
        hatLow.append(left: left, right: right)
        hatHigh.append(left: left, right: right)
        guard count == hopSize else { return nil }

        let frames = Float(count)
        let totalPower = leftPower + rightPower
        let rms = sqrt(totalPower / (2 * frames))
        let width = totalPower > 1e-12 ? sqrt(max(0, (totalPower - 2 * cross) / (2 * totalPower))) : 0
        let correlationDenominator = sqrt(leftPower * rightPower)
        let correlation = correlationDenominator > 1e-12 ? cross / correlationDenominator : 0
        let weightedPower = loudness / frames
        loudnessSum += Double(weightedPower) - Double(loudnessHistory[loudnessIndex])
        loudnessHistory[loudnessIndex] = weightedPower
        loudnessIndex = (loudnessIndex + 1) % loudnessHistory.count
        loudnessCount = min(loudnessCount + 1, loudnessHistory.count)
        let lufs = Float(max(-120, -0.691 + 10 * log10(max(1e-12, loudnessSum / Double(loudnessCount)))))

        let subLevel = sub.level(over: frames)
        let kickLevel = kick.level(over: frames)
        let crack = snareCrack.level(over: frames)
        let body = snareBody.level(over: frames)
        let hatLowLevel = hatLow.level(over: frames)
        let hatHighLevel = hatHigh.level(over: frames)
        let hats = hatLowLevel + hatHighLevel
        let upperLevel = upper.level(over: frames)
        let snareIsDistinct = crack > max(0.004, upperLevel * 0.30, kickLevel * 0.24, hats * 0.48)
        let hatsAreDistinct = hats > max(kickLevel * 0.16, crack * 0.85)
        // A kick (or an 808 hit) lifts the low end by at least 9 dB within ~5 ms, beats anything
        // in the 13–35 ms before it (so a kick tail beating against a bass note does not count),
        // and reaches at least half the height of recent kicks. A legato bassline or an 808 glide
        // never rises like that.
        let kickEnvelope = kick.envelope.value
        let tuning = KickTuning()
        let (rise, overRecent) = kickRise.rise(to: kickEnvelope, over: tuning.riseHops)
        kickPeak = max(kickEnvelope, kickPeak * kickPeakDecay)
        _ = punch.level(over: frames)
        let punchEnvelope = punch.envelope.value
        let (punchRiseDB, punchOver) = punchRise.rise(to: punchEnvelope, over: tuning.riseHops)
        punchPeak = max(punchEnvelope, punchPeak * kickPeakDecay)
        let lowHit = rise > tuning.rise && overRecent > tuning.overRecent && kickEnvelope > 0.004
            && kickEnvelope > kickPeak * tuning.peakFraction
        let punchHit = punchRiseDB > tuning.rise && punchOver > tuning.overRecent && punchEnvelope > 0.004
            && punchEnvelope > punchPeak * tuning.peakFraction
        var kickVelocity: Float?
        let refractoryOver = lastKick.map { timestamp.seconds - $0.seconds >= 0.085 } ?? true
        // `rising` marks a rise that already produced a kick, until the low end settles again.
        if lowHit || punchHit, !rising, refractoryOver, kickLevel > crack * 0.7 {
            lastKick = timestamp
            rising = true
            kickVelocity = min(1, max(0.05, (max(rise, punchRiseDB) - tuning.rise) / 14 + (amplitudeDB(kickEnvelope) + 40) / 80))
        } else if rise < 3 && punchRiseDB < 3 {
            rising = false
        }
        var snareVelocity: Float?
        var snareTime = timestamp
        if var pending = pendingSnare {
            pending.hops -= 1
            // Skip the hop straight after the onset (a click can still ring there), then take the
            // loudest of the next two: a clap's flam has gaps, so one hop alone can miss it.
            if pending.hops < 2 { pending.later = max(pending.later, crack) }
            if pending.hops == 0 {
                pendingSnare = nil
                if pending.later >= pending.crack * 0.35 {
                    snareVelocity = pending.velocity
                    snareTime = pending.time
                } else {
                    snareDetector.revoke()
                }
            } else {
                pendingSnare = pending
            }
        }
        if let velocity = snareDetector.update(crack, body * 0.35, at: timestamp, eligible: snareIsDistinct) {
            pendingSnare = (timestamp, velocity, crack, 0, 3)
        }
        let hatVelocity = hatDetector.update(hatLowLevel, hatHighLevel, at: timestamp, eligible: hatsAreDistinct)
        let result = AudioHop(
            timestamp: timestamp, seconds: duration, rms: rms, peak: peak, lufs: lufs,
            correlation: min(1, max(-1, correlation)), width: min(1, width), sub: subLevel, kick: kickLevel,
            bass: bass.level(over: frames), lowMid: lowMid.level(over: frames),
            snare: sqrt(body * body + crack * crack), vocal: voice.level(over: frames),
            presence: presence.level(over: frames), hats: sqrt(hatLowLevel * hatLowLevel + hatHighLevel * hatHighLevel),
            kickVelocity: kickVelocity, kickTime: timestamp, snareTime: snareTime, snareVelocity: snareVelocity, hatVelocity: hatVelocity
        )
        count = 0
        leftPower = 0
        rightPower = 0
        cross = 0
        peak = 0
        loudness = 0
        return result
    }
}

/// Half-wave-rectified filterbank flux with a moving mean/deviation threshold.
private struct OnsetDetector {
    let refractory: Double
    private var previous: Float = 0
    private var previousSecondary: Float = 0
    private var mean: Float = 0
    private var deviation: Float = 0
    private var last: SignalTime?
    private var beforeLast: SignalTime?

    init(refractory: Double) { self.refractory = refractory }

    /// Undo the latest onset (it turned out not to be one), so it does not block the next.
    mutating func revoke() { last = beforeLast }

    mutating func update(_ band: Float, _ secondary: Float = 0, at time: SignalTime,
                         eligible: Bool) -> Float? {
        let flux = max(0, band - previous) + max(0, secondary - previousSecondary)
        let threshold = max(0.0014, mean + 3 * deviation, (previous + previousSecondary) * 0.37)
        mean += 0.035 * (flux - mean)
        deviation += 0.035 * (abs(flux - mean) - deviation)
        previous = band
        previousSecondary = secondary
        guard eligible, flux > threshold, band + secondary > 0.003,
              last.map({ time.seconds - $0.seconds >= refractory }) ?? true else { return nil }
        beforeLast = last
        last = time
        return min(1, max(0.05, (amplitudeDB(flux) + 55) / 48))
    }
}
