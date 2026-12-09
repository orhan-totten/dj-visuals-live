import Foundation
import OOCore

/// A deterministic 120 BPM kick band for the foundation scene.
public struct PulseSimulator: Sendable {
    private let start: SignalTime

    public init(start: SignalTime = .now) {
        self.start = start
    }

    public func sample(at time: SignalTime) -> SignalSample<AudioFeatures> {
        let elapsed = time >= start ? Double(time.nanoseconds - start.nanoseconds) / 1_000_000_000 : 0
        let phase = (elapsed * 2).truncatingRemainder(dividingBy: 1)
        var features = AudioFeatures()
        features.kick = Float(0.5 + 0.5 * cos(phase * 2 * .pi))
        features.isSilent = false
        return SignalSample(features, at: time)
    }
}
