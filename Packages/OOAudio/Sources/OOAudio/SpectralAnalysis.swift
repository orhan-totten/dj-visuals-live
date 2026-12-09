import Accelerate
import Foundation
import OOCore

final class SpectralAnalysis {
    static let windowSize = 1024
    static let hopSize = 512
    private static let logSize: vDSP_Length = 10
    private static let binCount = AudioSpectrum.linearCount

    let sampleRate: Double
    private let setup: FFTSetup
    private let window: [Float]
    private var leftHistory = [Float](repeating: 0, count: windowSize)
    private var rightHistory = [Float](repeating: 0, count: windowSize)
    private var ordered = [Float](repeating: 0, count: windowSize)
    private var real = [Float](repeating: 0, count: binCount)
    private var imaginary = [Float](repeating: 0, count: binCount)
    private var powers = [Float](repeating: 0, count: binCount)
    private var rightPowers = [Float](repeating: 0, count: binCount)
    private var previous = [Float](repeating: 0, count: binCount)
    private var linear = [Float](repeating: 0, count: binCount)
    private var log = [Float](repeating: 0, count: AudioSpectrum.logCount)
    private var index = 0
    private var remaining = windowSize
    private let logRanges: [Range<Int>]
    private let powerScale: Float

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        guard let setup = vDSP_create_fftsetup(Self.logSize, FFTRadix(kFFTRadix2)) else {
            preconditionFailure("Could not allocate FFT")
        }
        self.setup = setup
        var window = leftHistory
        vDSP_hann_window(&window, vDSP_Length(Self.windowSize), Int32(vDSP_HANN_NORM))
        self.window = window
        let coherentSum = window.reduce(0, +)
        powerScale = 0.5 / (coherentSum * coherentSum)
        let top = min(20_000, sampleRate / 2)
        let spacing = sampleRate / Double(Self.windowSize)
        logRanges = (0..<AudioSpectrum.logCount).map { bin in
            let lower = 20 * pow(top / 20, Double(bin) / Double(AudioSpectrum.logCount))
            let upper = 20 * pow(top / 20, Double(bin + 1) / Double(AudioSpectrum.logCount))
            let first = max(1, min(Self.binCount - 1, Int((lower / spacing).rounded())))
            let end = min(Self.binCount, max(first + 1, Int((upper / spacing).rounded(.up))))
            return first..<end
        }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Returns true every 512 frames once a complete 1024-frame window is available.
    func append(left: Float, right: Float) -> Bool {
        leftHistory[index] = left
        rightHistory[index] = right
        index = (index + 1) & (Self.windowSize - 1)
        remaining -= 1
        guard remaining == 0 else { return false }
        remaining = Self.hopSize
        transform(leftHistory, into: &powers)
        transform(rightHistory, into: &rightPowers)
        powers.withUnsafeMutableBufferPointer { powers in
            var scale = powerScale
            vDSP_vadd(powers.baseAddress!, 1, rightPowers, 1, powers.baseAddress!, 1, vDSP_Length(Self.binCount))
            vDSP_vsmul(powers.baseAddress!, 1, &scale, powers.baseAddress!, 1, vDSP_Length(Self.binCount))
        }
        return true
    }

    private func transform(_ history: [Float], into power: inout [Float]) {
        let tail = Self.windowSize - index
        ordered.withUnsafeMutableBufferPointer { ordered in
            history.withUnsafeBufferPointer { history in
                ordered.baseAddress!.update(from: history.baseAddress! + index, count: tail)
                (ordered.baseAddress! + tail).update(from: history.baseAddress!, count: index)
            }
            vDSP_vmul(ordered.baseAddress!, 1, window, 1, ordered.baseAddress!, 1, vDSP_Length(Self.windowSize))
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    ordered.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.binCount) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.binCount))
                    }
                    vDSP_fft_zrip(setup, &split, 1, Self.logSize, FFTDirection(FFT_FORWARD))
                    split.realp[0] = 0
                    split.imagp[0] = 0
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.binCount))
                }
            }
        }
    }

    func band(_ range: ClosedRange<Double>) -> Float {
        let spacing = sampleRate / Double(Self.windowSize)
        let first = max(1, Int((range.lowerBound / spacing - 0.5).rounded(.up)))
        let last = min(Self.binCount - 1, Int((range.upperBound / spacing + 0.5).rounded(.down)))
        guard first <= last else { return 0 }
        var power: Float = 0
        for index in first...last {
            let center = Double(index) * spacing
            let overlap = min(center + spacing / 2, range.upperBound) - max(center - spacing / 2, range.lowerBound)
            power += powers[index] * Float(max(0, overlap) / spacing)
        }
        return sqrt(power / 3)
    }

    func descriptors() -> (centroid: Float, flatness: Float, flux: Float) {
        var total: Float = 0, weighted: Float = 0, logPower: Float = 0, flux: Float = 0, amplitude: Float = 0
        let highest = min(Self.binCount - 1, Int(20_000 * Double(Self.windowSize) / sampleRate))
        for index in 1...highest {
            let power = powers[index]
            let magnitude = sqrt(power)
            total += power
            amplitude += magnitude
            weighted += Float(index) * magnitude
            logPower += logf(max(power, 1e-15))
            flux += max(0, magnitude - previous[index])
            previous[index] = magnitude
        }
        guard total > 1e-12 else { return (0, 0, 0) }
        let centroid = amplitude > 0 ? weighted / amplitude / Float(highest) : 0
        let flatness = min(1, exp(logPower / Float(highest)) / (total / Float(highest)))
        return (centroid, flatness, min(1, flux / max(0.01, amplitude)))
    }

    func spectrum() -> AudioSpectrum {
        func normalized(_ power: Float) -> Float {
            max(0, min(1, 1 - 10 * log10f(max(1e-8, power)) / AudioSpectrum.floorDBFS))
        }
        for index in linear.indices { linear[index] = normalized(powers[index]) }
        for index in log.indices {
            log[index] = linear[logRanges[index]].max() ?? 0
        }
        return log.withUnsafeBufferPointer { log in
            linear.withUnsafeBufferPointer { AudioSpectrum(sampleRate: sampleRate, log: log, linear: $0) }
        }
    }
}
