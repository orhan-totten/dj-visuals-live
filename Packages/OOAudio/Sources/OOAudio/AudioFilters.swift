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

func amplitudeDB(_ amplitude: Float) -> Float {
    20 * log10f(max(1e-6, amplitude))
}
