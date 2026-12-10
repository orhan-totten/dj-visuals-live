import Foundation
import OOCore

/// One row of a simulated Serato history session.
public struct SimTrack: Codable, Equatable, Sendable {
    public var deck: SimDeck
    public var title: String
    public var artist: String
    public var album: String?
    public var genre: String?
    public var bpm: Double?
    public var key: String?
    public var comment: String?
    public var file: String?

    public init(deck: SimDeck, title: String, artist: String, album: String? = nil, genre: String? = nil,
                bpm: Double? = nil, key: String? = nil, comment: String? = nil, file: String? = nil) {
        self.deck = deck
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.bpm = bpm
        self.key = key
        self.comment = comment
        self.file = file
    }
}

/// Writes `.session` files in Serato's history chunk layout: a `vrsn` chunk, then one `oent`
/// chunk per row wrapping an `adat` record of numbered fields (UTF-16BE strings, big-endian integers).
public struct SessionFileWriter: Sendable {
    public struct Row: Equatable, Sendable {
        public var track: SimTrack
        public var startedAt: Date
        public var ejected: Bool

        public init(track: SimTrack, startedAt: Date, ejected: Bool = false) {
            self.track = track
            self.startedAt = startedAt
            self.ejected = ejected
        }
    }

    public init() {}

    public func encode(_ rows: [Row]) -> Data {
        var data = chunk("vrsn", utf16("1.0/Serato Scratch LIVE Review"))
        for (index, row) in rows.enumerated() {
            var record = Data()
            record += field(1, integer(UInt32(index + 1)))
            if let file = row.track.file { record += field(2, utf16(file)) }
            record += field(6, utf16(row.track.title))
            record += field(7, utf16(row.track.artist))
            if let album = row.track.album { record += field(8, utf16(album)) }
            if let genre = row.track.genre { record += field(9, utf16(genre)) }
            if let bpm = row.track.bpm { record += field(15, integer(UInt32(max(0, bpm.rounded())))) }
            if let comment = row.track.comment { record += field(17, utf16(comment)) }
            record += field(28, integer(UInt32(max(0, row.startedAt.timeIntervalSince1970))))
            record += field(31, integer(UInt32(row.track.deck.deck.number)))
            if let key = row.track.key { record += field(51, utf16(key)) }
            if row.ejected { record += field(70, integer(1)) }
            data += chunk("oent", chunk("adat", record))
        }
        return data
    }

    /// Writes atomically, so a reader polling the folder never sees half a file.
    public func write(_ rows: [Row], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode(rows).write(to: url, options: .atomic)
    }

    private func chunk(_ tag: String, _ payload: Data) -> Data { Data(tag.utf8) + integer(UInt32(payload.count)) + payload }
    private func field(_ key: UInt32, _ value: Data) -> Data { integer(key) + integer(UInt32(value.count)) + value }
    private func integer(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private func utf16(_ text: String) -> Data { text.data(using: .utf16BigEndian) ?? Data() }
}
