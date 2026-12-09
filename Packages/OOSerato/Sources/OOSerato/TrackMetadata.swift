import Foundation

public struct SeratoArtwork: Equatable, Sendable {
    public let data: Data
    public let mediaType: String
}

public struct SeratoCue: Equatable, Sendable {
    public let index: Int
    public let seconds: Double
    public let name: String
    public let rgb: UInt32
}

public struct SeratoBeatGridMarker: Equatable, Sendable {
    public enum Continuation: Equatable, Sendable {
        case beatsToNext(UInt32)
        case tempo(Double)
    }

    public let seconds: Double
    public let continuation: Continuation
}

public struct SeratoMediaMetadata: Equatable, Sendable {
    public internal(set) var title: String?
    public internal(set) var artist: String?
    public internal(set) var album: String?
    public internal(set) var genre: String?
    public internal(set) var bpm: Double?
    public internal(set) var key: String?
    public internal(set) var comment: String?
    public internal(set) var grouping: String?
    public internal(set) var artwork: SeratoArtwork?
    public internal(set) var cues: [SeratoCue] = []
    public internal(set) var beatGrid: [SeratoBeatGridMarker] = []
    public internal(set) var beatGridLocked: Bool?

    public init() {}

    /// Keep the session's metadata where available and fill gaps from the media file.
    public func fillingGaps(in track: SeratoTrack) -> SeratoTrack {
        SeratoTrack(deck: track.deck,
                    title: track.title.isEmpty ? title ?? "" : track.title,
                    artist: track.artist.isEmpty ? artist ?? "" : track.artist,
                    album: track.album ?? album, genre: track.genre ?? genre, bpm: track.bpm ?? bpm,
                    key: track.key ?? key, comment: track.comment ?? comment,
                    grouping: track.grouping ?? grouping, file: track.file, startedAt: track.startedAt)
    }

    mutating func setText(_ keyPath: WritableKeyPath<Self, String?>, _ text: String?) {
        guard self[keyPath: keyPath] == nil, let text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self[keyPath: keyPath] = text
    }

    mutating func setBPM(_ value: Double?) {
        if bpm == nil, let value, value.isFinite, value > 0 { bpm = value }
    }

    mutating func readSeratoObject(_ name: String, payload: Data) {
        var reader = BinaryReader(payload)
        switch name {
        case "Serato Markers2":
            guard reader.take(2) == Data([1, 1]), let base64 = reader.take(reader.remaining),
                  let content = decodeSeratoBase64(base64) else { return }
            reader = BinaryReader(content)
            guard reader.take(2) == Data([1, 1]) else { return }
            while let type = reader.terminated(), !type.isEmpty,
                  let size = reader.uint32(), let entry = reader.take(Int(size)) {
                switch type {
                case "BPMLOCK":
                    if entry.count == 1 { beatGridLocked = entry.first == 1 }
                case "CUE":
                    var cue = BinaryReader(entry)
                    guard cue.take(1) != nil, let index = cue.take(1)?.first,
                          let milliseconds = cue.uint32(), cue.take(1) != nil,
                          let colors = cue.take(3), cue.take(2) != nil,
                          let label = cue.terminated() else { continue }
                    let rgb = colors.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    cues.append(SeratoCue(index: Int(index), seconds: Double(milliseconds) / 1000,
                                         name: label, rgb: rgb))
                default: break
                }
            }
        case "Serato BeatGrid":
            guard reader.take(2) == Data([1, 0]), let count = reader.uint32(),
                  reader.remaining >= 1, Int(count) <= (reader.remaining - 1) / 8 else { return }
            var markers: [SeratoBeatGridMarker] = []
            for index in 0..<count {
                guard let timeBits = reader.uint32(), let value = reader.uint32() else { return }
                let seconds = Double(Float(bitPattern: timeBits))
                guard seconds.isFinite else { return }
                if index + 1 == count {
                    let tempo = Double(Float(bitPattern: value))
                    guard tempo.isFinite, tempo > 0 else { return }
                    markers.append(.init(seconds: seconds, continuation: .tempo(tempo)))
                } else {
                    markers.append(.init(seconds: seconds, continuation: .beatsToNext(value)))
                }
            }
            beatGrid = markers
        default: break
        }
    }
}

func decodeSeratoBase64(_ data: Data) -> Data? {
    var text = data.filter { ![0, 9, 10, 13, 32].contains($0) }
    while text.last == 61 { text.removeLast() }
    if text.count % 4 == 1 { text.append(65) }
    while text.count % 4 != 0 { text.append(61) }
    return Data(base64Encoded: text)
}

/// Reads only metadata regions of a local media file. Use from a control worker.
public struct TrackMetadataReader: Sendable {
    public init() {}

    public func read(from url: URL, includeArtwork: Bool = true) throws -> SeratoMediaMetadata {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        let header = try file.bytes(at: 0, count: Int(min(12, end))) ?? Data()
        if header.prefix(3) == Data("ID3".utf8) {
            return try readID3(file, at: 0, end: end, includeArtwork: includeArtwork)
        }
        if let offset = try embeddedID3Offset(file, header: header, end: end) {
            return try readID3(file, at: offset.start, end: offset.end, includeArtwork: includeArtwork)
        }

        switch url.pathExtension.lowercased() {
        case "m4a", "mp4", "m4v", "m4b", "mov":
            return try readMP4(file, end: end, includeArtwork: includeArtwork)
        default:
            if header.dropFirst(4).prefix(4) == Data("ftyp".utf8) {
                return try readMP4(file, end: end, includeArtwork: includeArtwork)
            }
            return SeratoMediaMetadata()
        }
    }

    private func embeddedID3Offset(_ file: FileHandle, header: Data, end: UInt64) throws -> (start: UInt64, end: UInt64)? {
        let aiff = header.prefix(4) == Data("FORM".utf8)
        guard aiff || header.prefix(4) == Data("RIFF".utf8) else { return nil }
        var offset: UInt64 = 12
        while offset <= end, end - offset >= 8 {
            guard let header = try file.bytes(at: offset, count: 8) else { return nil }
            let lengthBytes = header.suffix(4)
            let length = aiff ? beNumber(lengthBytes) : beNumber(Data(lengthBytes.reversed()))
            let start = offset + 8
            guard length <= end - start else { return nil }
            if header.prefix(4) == Data("ID3 ".utf8) || header.prefix(4) == Data("id3 ".utf8) {
                return (start, start + length)
            }
            offset = start + length + length % 2
        }
        return nil
    }
}

extension FileHandle {
    func bytes(at offset: UInt64, count: Int) throws -> Data? {
        try seek(toOffset: offset)
        guard let data = try read(upToCount: count), data.count == count else { return nil }
        return data
    }
}

func beNumber(_ bytes: Data) -> UInt64 {
    bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
}
