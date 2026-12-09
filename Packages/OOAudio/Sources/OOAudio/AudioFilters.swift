import Foundation

struct Biquad {
    let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) {
        self.b0 = Float(b0)
        self.b1 = Float(b1)
        self.b2 = Float(b2)
        self.a1 = Float(a1)
        self.a2 = Float(a2)
    }

    mutating func filter(_ input: Float) -> Float {
        let output = b0 * input + z1
        z1 = b1 * input - a1 * output + z2
        z2 = b2 * input - a2 * output
        return output
    }

    /// Butterworth high- and low-pass sections, for bands with steep, flat-topped edges.
    static func highpass(_ hz: Double, rate: Double) -> Self {
        let omega = 2 * Double.pi * min(hz, rate * 0.45) / rate
        let alpha = sin(omega) / (2 * 0.7071067811865476)
        let a0 = 1 + alpha, c = cos(omega)
        return Biquad((1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0)
    }

    static func lowpass(_ hz: Double, rate: Double) -> Self {
        let omega = 2 * Double.pi * min(hz, rate * 0.45) / rate
        let alpha = sin(omega) / (2 * 0.7071067811865476)
        let a0 = 1 + alpha, c = cos(omega)
        return Biquad((1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0)
    }

    static func bandpass(_ low: Double, _ high: Double, rate: Double) -> Self {
        let upper = min(rate * 0.49, high)
        guard upper > low else { return Biquad(0, 0, 0, 0, 0) }
        let center = sqrt(low * upper)
        let omega = 2 * Double.pi * center / rate
        let alpha = sin(omega) * (upper - low) / (2 * center)
        let a0 = 1 + alpha
        return Biquad(alpha / a0, 0, -alpha / a0, -2 * cos(omega) / a0, (1 - alpha) / a0)
    }
}

/// The two BS.1770 K-weighting stages, with coefficients calculated for the device rate.
struct LoudnessFilter {
    var shelf: Biquad
    var highpass: Biquad

    init(rate: Double) {
        let shelfK = tan(Double.pi * 1681.974450955533 / rate)
        let shelfQ = 0.7071752369554196
        let high = pow(10.0, 3.999843853973347 / 20)
        let middle = pow(high, 0.4996667741545416)
        let shelfA0 = 1 + shelfK / shelfQ + shelfK * shelfK
        shelf = Biquad(
            (high + middle * shelfK / shelfQ + shelfK * shelfK) / shelfA0,
            2 * (shelfK * shelfK - high) / shelfA0,
            (high - middle * shelfK / shelfQ + shelfK * shelfK) / shelfA0,
            2 * (shelfK * shelfK - 1) / shelfA0,
            (1 - shelfK / shelfQ + shelfK * shelfK) / shelfA0
        )
        let filterK = tan(Double.pi * 38.13547087602444 / rate)
        let filterQ = 0.5003270373238773
        let filterA0 = 1 + filterK / filterQ + filterK * filterK
        highpass = Biquad(1, -2, 1, 2 * (filterK * filterK - 1) / filterA0,
                          (1 - filterK / filterQ + filterK * filterK) / filterA0)
    }

    mutating func filter(_ input: Float) -> Float { highpass.filter(shelf.filter(input)) }
}

/// A band with Butterworth edges: 24 dB/octave with `sharp` false, 48 dB/octave with it true.
struct SteepBand {
    private var stages: (Biquad, Biquad, Biquad, Biquad, Biquad, Biquad, Biquad, Biquad)

    init(_ low: Double, _ high: Double, rate: Double, sharp: Bool = false) {
        let pass = Biquad(1, 0, 0, 0, 0)
        let hp = Biquad.highpass(low, rate: rate)
        let lp = high >= rate * 0.45 ? pass : Biquad.lowpass(high, rate: rate)
        stages = (hp, hp, lp, lp, sharp ? hp : pass, sharp ? hp : pass, sharp ? lp : pass, sharp ? lp : pass)
    }

    mutating func filter(_ x: Float) -> Float {
        let a = stages.3.filter(stages.2.filter(stages.1.filter(stages.0.filter(x))))
        return stages.7.filter(stages.6.filter(stages.5.filter(stages.4.filter(a))))
    }
}

/// Peak follower: instant attack, exponential release.
struct Envelope {
    private let release: Float
    private(set) var value: Float = 0

    init(releaseSeconds: Double, rate: Double) { release = Float(exp(-1 / (releaseSeconds * rate))) }

    mutating func follow(_ x: Float) {
        value = max(abs(x), value * release)
    }
}

/// Keeps the tenth and ninetieth percentiles of a sliding dB histogram.
struct RollingRange {
    private var history: [Int]
    private var histogram = [Int](repeating: 0, count: 65)
    private var index = 0
    private var count = 0
    private var updates = 0
    private var low: Float = -65
    private var high: Float = -15

    init(capacity: Int) { history = [Int](repeating: 0, count: capacity) }

    mutating func add(_ db: Float) {
        let bin = min(64, max(0, Int((db + 112) / 2)))
        if count < history.count { count += 1 } else { histogram[history[index]] -= 1 }
        history[index] = bin
        histogram[bin] += 1
        index = (index + 1) % history.count
        updates += 1
        guard updates >= 8 else { return }
        updates = 0
        let tenth = count / 10
        let ninetieth = count * 9 / 10
        var total = 0
        var lower: Float?
        for bin in histogram.indices {
            total += histogram[bin]
            let db = Float(bin * 2 - 112)
            if lower == nil && total > tenth { lower = db }
            if total > ninetieth {
                let targetHigh = max(-70, db)
                high += 0.25 * (targetHigh - high)
                let targetLow = min(lower ?? db, targetHigh - 24)
                low += 0.25 * (targetLow - low)
                break
            }
        }
    }

    func normalize(_ db: Float) -> Float {
        min(1, max(0, (db - low) / max(24, high - low)))
    }
}

/// One band's meter: 0 at `window` dB under its reference, 1 at the reference.
/// The reference is the band's own recent loud level, held and released slowly, or the level the
/// band would have in the current mix, whichever is higher. A quiet band therefore reads quiet,
/// and a breakdown or room noise is never stretched up to fill the meter.
struct BandMeter {
    static let window: Float = 21
    /// Where a band sits, relative to the whole mix, when it is clearly present.
    let mixOffset: Float
    private var history: [Int]
    private var histogram = [Int](repeating: 0, count: 66)
    private var index = 0
    private var count = 0
    private var updates = 0
    private(set) var held: Float = -120
    private var smoothed: Float = -120
    private let attack: Float
    private let release: Float

    /// `rate` is updates per second; the loud level is the 90th percentile over `seconds`.
    init(rate: Double, seconds: Double = 8, mixOffset: Float, attackSeconds: Double = 0.004,
         releaseSeconds: Double = 0.06) {
        history = [Int](repeating: 0, count: max(16, Int(rate * seconds)))
        self.mixOffset = mixOffset
        attack = Float(min(1, 1 / (rate * attackSeconds)))
        release = Float(min(1, 1 / (rate * releaseSeconds)))
        heldRelease = Float(0.75 / rate)
    }

    private let heldRelease: Float

    /// Adds a level in dBFS and returns the smoothed level.
    @discardableResult
    mutating func add(_ db: Float) -> Float {
        let db = db.isFinite ? max(-120, db) : -120
        smoothed += (db > smoothed ? attack : release) * (db - smoothed)
        let bin = min(65, max(0, Int((smoothed + 120) / 2)))
        if count < history.count { count += 1 } else { histogram[history[index]] -= 1 }
        history[index] = bin
        histogram[bin] += 1
        index = (index + 1) % history.count
        updates += 1
        if updates >= 8 {
            var total = 0
            let ninetieth = count * 9 / 10
            for bin in histogram.indices {
                total += histogram[bin]
                if total > ninetieth {
                    let loud = Float(bin * 2 - 120)
                    // Rise quickly to new material; fall slowly so a breakdown stays quiet.
                    held = loud > held ? held + 0.5 * (loud - held) : max(loud, held - heldRelease * Float(updates))
                    break
                }
            }
            updates = 0
        }
        return smoothed
    }

    /// `mix` is the held level of the whole mix; `floor` the quietest level treated as music.
    func value(mix: Float, floor: Float = -50) -> Float {
        let reference = max(held, mix + mixOffset, floor + mixOffset)
        return min(1, max(0, (smoothed - (reference - Self.window)) / Self.window))
    }
}

func amplitudeDB(_ amplitude: Float) -> Float {
    20 * log10f(max(1e-6, amplitude))
}
