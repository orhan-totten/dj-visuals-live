import Foundation
import OOCore

public protocol SeratoSimulator {
    func start(deckA: URL, deckB: URL?, bpm: Double) throws
    func setCrossfader(_ position: Float)
    func stop()
}

public struct SimulatorCue: Codable, Equatable, Sendable {
    public let seconds: Double
    public let crossfader: Float

    public init(seconds: Double, crossfader: Float) {
        self.seconds = seconds
        self.crossfader = crossfader
    }
}
