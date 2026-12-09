import Foundation
import OOCore

public enum FlashLimitMode: UInt32, CaseIterable, Sendable {
    case strict, standard, off
}

public struct RenderQuality: Equatable, Sendable {
    public let scale: Float
    public let particleScale: Float
}

public struct RenderPerformanceGovernor: Sendable {
    public var targetFPS: Double
    public var enabled: Bool
    public private(set) var quality: RenderQuality
    private var maximumScale: Float
    private var slowSince: SignalTime?
    private var fastSince: SignalTime?
    private var cadence: Double?

    public init(targetFPS: Double = 60, scale: Float = 1, enabled: Bool = true) {
        self.targetFPS = targetFPS
        self.enabled = enabled
        maximumScale = finiteClamp(scale, 0.5...1, fallback: 1)
        quality = RenderQuality(scale: maximumScale, particleScale: 1)
    }

    public mutating func setMaximumScale(_ scale: Float) {
        let next = finiteClamp(scale, 0.5...1, fallback: 1)
        let wasAtMaximum = maximumScale == quality.scale
        maximumScale = next
        let scale = wasAtMaximum || !enabled ? next : min(next, quality.scale)
        quality = RenderQuality(scale: scale, particleScale: enabled ? quality.particleScale : 1)
    }

    /// The caller supplies elapsed presentation time or GPU frame time, whichever is larger.
    public mutating func observe(frameSeconds: Double, at time: SignalTime,
                                 thermal: ProcessInfo.ThermalState = .nominal) {
        guard enabled else {
            quality = RenderQuality(scale: maximumScale, particleScale: 1)
            slowSince = nil
            fastSince = nil
            cadence = nil
            return
        }
        guard frameSeconds.isFinite, frameSeconds > 0, targetFPS.isFinite, targetFPS > 0 else { return }
        let previous = cadence ?? frameSeconds
        let filtered = previous + 0.12 * (frameSeconds - previous)
        cadence = filtered
        let hot = thermal == .serious || thermal == .critical
        if filtered > 1.04 / targetFPS || hot {
            fastSince = nil
            if slowSince == nil { slowSince = time }
            guard let slowSince, time.seconds - slowSince.seconds >= 2 else { return }
            if quality.scale > 0.5 {
                quality = RenderQuality(scale: max(0.5, quality.scale - 0.125), particleScale: quality.particleScale)
            } else {
                quality = RenderQuality(scale: quality.scale, particleScale: max(0.25, quality.particleScale - 0.25))
            }
            self.slowSince = time
        } else {
            slowSince = nil
            if fastSince == nil { fastSince = time }
            guard let fastSince, time.seconds - fastSince.seconds >= 8 else { return }
            if quality.particleScale < 1 {
                quality = RenderQuality(scale: quality.scale, particleScale: min(1, quality.particleScale + 0.25))
            } else {
                quality = RenderQuality(scale: min(maximumScale, quality.scale + 0.125), particleScale: 1)
            }
            self.fastSince = time
        }
    }
}

public struct RenderStatus: Sendable {
    public let quality: RenderQuality
    public let flashLimiterActive: Bool
    public let invalidFrameCount: Int
    public let isUsingSafeScene: Bool
}

struct Strobe {
    static func value(rate: GlobalEffects.StrobeRate?, amount: Float, frame: FrameContext,
                      limiter: FlashLimitMode) -> Float {
        guard let rate else { return 0 }
        let reported = frame.signals.tempo?.value.bpm ?? 0
        let bpm = reported.isFinite && reported > 0 ? reported : 120
        var subdivisions = Double(rate.rawValue)
        if limiter != .off {
            while subdivisions * bpm / 60 > 3 { subdivisions *= 0.5 }
        }
        let beat = frame.beat != 0 || reported > 0 ? frame.beat : frame.time.seconds * bpm / 60
        let position = beat * subdivisions
        return position - floor(position) < 0.5 ? finiteClamp(amount, 0...1) : 0
    }
}

struct RenderHeartbeat: Sendable {
    private var lastPulse: SignalTime
    private var submission: SignalTime?
    private var firstFailure: SignalTime?

    init(at time: SignalTime) { lastPulse = time }

    mutating func pulse(at time: SignalTime) { lastPulse = time }

    mutating func begin(at time: SignalTime) -> Bool {
        guard submission == nil, firstFailure == nil else { return false }
        submission = time
        return true
    }

    mutating func finish(at time: SignalTime, succeeded: Bool) {
        submission = nil
        if succeeded { firstFailure = nil } else if firstFailure == nil { firstFailure = time }
    }

    func hasStalled(at time: SignalTime) -> Bool {
        let oldest = min(lastPulse, submission ?? time, firstFailure ?? time)
        return time.nanoseconds > oldest.nanoseconds && time.nanoseconds - oldest.nanoseconds > 500_000_000
    }
}
