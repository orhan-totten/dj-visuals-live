import Foundation
import OOCore

private struct StereoBand {
    private var left: Biquad
    private var right: Biquad
    private var secondLeft: Biquad?
    private var secondRight: Biquad?
    private var power: Float = 0

    init(_ low: Double, _ high: Double, rate: Double, steep: Bool = false) {
        left = .bandpass(low, high, rate: rate)
        right = left
        secondLeft = steep ? left : nil
        secondRight = secondLeft
    }

    mutating func append(left lhs: Float, right rhs: Float) {
        var l = left.filter(lhs)
        var r = right.filter(rhs)
        l = secondLeft?.filter(l) ?? l
        r = secondRight?.filter(r) ?? r
        power += 0.5 * (l * l + r * r)
    }

    mutating func level(over count: Float) -> Float {
        let level = sqrt(power / count)
        power = 0
        return level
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
    let kickVelocity: Float?
    let snareVelocity: Float?
    let hatVelocity: Float?
}

struct FastAudioAnalysis {
    private let hopSize: Int
    private let duration: Double
    private var count = 0
    private var timestamp = SignalTime(nanoseconds: 0)
    private var leftPower: Float = 0, rightPower: Float = 0, cross: Float = 0, peak: Float = 0
    private var loudness: Float = 0, loudnessSum: Double = 0
    private var loudnessHistory: [Float]
    private var loudnessIndex = 0, loudnessCount = 0
    private var lufsLeft: LoudnessFilter
    private var lufsRight: LoudnessFilter
    private var sub: StereoBand
    private var kick: StereoBand
    private var snareBody: StereoBand
    private var snareCrack: StereoBand
    private var hatLow: StereoBand
    private var hatHigh: StereoBand
    private var kickDetector = OnsetDetector(refractory: 0.085)
    private var snareDetector = OnsetDetector(refractory: 0.334)
    private var hatDetector = OnsetDetector(refractory: 0.055)

    init(rate: Double) {
        hopSize = (44_100...48_000).contains(rate) ? 128 : max(1, Int((rate / 375).rounded()))
        duration = Double(hopSize) / rate
        loudnessHistory = [Float](repeating: 0, count: Int((3 / duration).rounded()))
        lufsLeft = LoudnessFilter(rate: rate)
        lufsRight = lufsLeft
        sub = StereoBand(20, 60, rate: rate)
        kick = StereoBand(50, 120, rate: rate)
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
        let snareIsDistinct = crack > max(0.004, rms * 0.30, kickLevel * 0.24, hats * 0.48)
        let hatsAreDistinct = hats > max(kickLevel * 0.16, crack * 0.85)
        let kickVelocity = kickDetector.update(kickLevel, at: timestamp, eligible: kickLevel > crack * 0.7)
        let snareVelocity = snareDetector.update(crack, body * 0.35, at: timestamp, eligible: snareIsDistinct)
        let hatVelocity = hatDetector.update(hatLowLevel, hatHighLevel, at: timestamp, eligible: hatsAreDistinct)
        let result = AudioHop(
            timestamp: timestamp, seconds: duration, rms: rms, peak: peak, lufs: lufs,
            correlation: min(1, max(-1, correlation)), width: min(1, width), sub: subLevel, kick: kickLevel,
            kickVelocity: kickVelocity, snareVelocity: snareVelocity, hatVelocity: hatVelocity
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

    init(refractory: Double) { self.refractory = refractory }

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
        last = time
        return min(1, max(0.05, (amplitudeDB(flux) + 55) / 48))
    }
}
