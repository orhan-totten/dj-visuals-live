import Foundation
import OOCore

/// Where the simulator writes its fake Serato history. The app tails this folder alongside
/// the real `~/Music/_Serato_`, so no setup is needed and real Serato data is never touched.
public enum SimulatorPaths {
    public static var seratoRoot: URL {
        URL.applicationSupportDirectory.appending(path: "OnOneVisuals/Simulator/_Serato_", directoryHint: .isDirectory)
    }

    public static var session: URL {
        seratoRoot.appending(path: "History/Sessions/oosim.session")
    }
}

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

/// A deck written as "a" or "b" in scenario JSON.
public enum SimDeck: String, Codable, Sendable, CaseIterable {
    case a, b, c, d
    public var deck: DeckID {
        switch self {
        case .a: .a
        case .b: .b
        case .c: .c
        case .d: .d
        }
    }
}
