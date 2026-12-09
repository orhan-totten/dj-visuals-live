import COOSignals

/// FFT magnitudes on a fixed dBFS scale, with the floor mapped to zero and 0 dBFS to one.
public struct AudioSpectrum: Sendable, BitwiseCopyable {
    public static let logCount = 32
    public static let linearCount = 512
    public static let floorDBFS: Float = -80

    private var storage = OOSpectrumStorage()
    public let sampleRate: Double

    public init(sampleRate: Double = 48_000) { self.sampleRate = sampleRate }

    public init(sampleRate: Double, log: UnsafeBufferPointer<Float>, linear: UnsafeBufferPointer<Float>) {
        precondition(log.count == Self.logCount && linear.count == Self.linearCount)
        self.init(sampleRate: sampleRate)
        withUnsafeMutableBytes(of: &storage.logBins) { $0.copyMemory(from: UnsafeRawBufferPointer(log)) }
        withUnsafeMutableBytes(of: &storage.linearBins) { $0.copyMemory(from: UnsafeRawBufferPointer(linear)) }
    }

    public func withLogBins<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R {
        try withUnsafeBytes(of: storage.logBins) { try body($0.bindMemory(to: Float.self)) }
    }

    public func withLinearBins<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R {
        try withUnsafeBytes(of: storage.linearBins) { try body($0.bindMemory(to: Float.self)) }
    }
}
