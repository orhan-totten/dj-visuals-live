import Foundation
import OOCore

public struct SeratoTrack: Equatable, Sendable {
    public let deck: DeckID?
    public let title: String
    public let artist: String
    public let album: String?
    public let genre: String?
    public let bpm: Double?
    public let key: String?
    public let comment: String?
    public let grouping: String?
    public let file: URL?
    public let startedAt: Date?

    public init(deck: DeckID? = nil, title: String, artist: String, album: String? = nil,
                genre: String? = nil, bpm: Double? = nil, key: String? = nil,
                comment: String? = nil, grouping: String? = nil, file: URL? = nil,
                startedAt: Date? = nil) {
        self.deck = deck
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.bpm = bpm
        self.key = key
        self.comment = comment
        self.grouping = grouping
        self.file = file
        self.startedAt = startedAt
    }
}

public protocol SeratoBridge {
    var processID: Int32? { get }
    func nowPlaying(on deck: DeckID) -> SeratoTrack?
    func consumeControllerMessage(_ bytes: [UInt8], at time: SignalTime)
}

public protocol SeratoSessionReader {
    func readTracks(from data: Data) throws -> [SeratoTrack]
}
