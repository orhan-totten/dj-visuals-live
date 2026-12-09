import Foundation
import Testing
@testable import OOSerato

@Test(arguments: ["id3v23.mp3", "tagged.m4a"])
func readsSeratoMediaTagsAndStandardMetadata(_ name: String) throws {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    let reader = TrackMetadataReader()
    let metadata = try reader.read(from: url)
    #expect(metadata.title == "Équinoxe")
    #expect(metadata.artist == "Aster")
    #expect(metadata.genre == "Techno")
    #expect(metadata.comment == "#vis:sunset")
    #expect(metadata.grouping == "Late")
    #expect(metadata.key == "Am")
    #expect(metadata.bpm == (name.hasSuffix(".mp3") ? 124.25 : 124))
    #expect(metadata.artwork?.mediaType == "image/png")
    #expect(metadata.artwork?.data.prefix(4) == Data([137, 80, 78, 71]))
    #expect(metadata.cues == [SeratoCue(index: 2, seconds: 3.456, name: "Étincelle", rgb: 0x1480ff)])
    #expect(metadata.beatGridLocked == true)
    #expect(metadata.beatGrid == [
        SeratoBeatGridMarker(seconds: 0.25, continuation: .beatsToNext(16)),
        SeratoBeatGridMarker(seconds: 8, continuation: .tempo(124)),
    ])
    let track = metadata.fillingGaps(in: SeratoTrack(deck: .a, title: "Session Title", artist: "", file: url))
    #expect(track.title == "Session Title")
    #expect(track.artist == "Aster")
    #expect(track.comment == "#vis:sunset")
    #expect(track.file == url)
    #expect(try reader.read(from: url, includeArtwork: false).artwork == nil)
}

@Test func readsExtendedID3v24AndFrameUnsynchronization() throws {
    let url = try #require(Bundle.module.url(forResource: "id3v24", withExtension: "mp3", subdirectory: "Fixtures"))
    let metadata = try TrackMetadataReader().read(from: url)
    #expect(metadata.title == "Équinoxe")
    #expect(metadata.cues.first?.name == "Étincelle")
}

@Test func truncatedTagAndOversizedBeatGridDegradeToEmptyMetadata() throws {
    let malformed = Data([73, 68, 51, 4, 0, 0, 0, 0, 0, 100, 0])
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
    defer { try? FileManager.default.removeItem(at: url) }
    try malformed.write(to: url)
    var metadata = try TrackMetadataReader().read(from: url)
    #expect(metadata == SeratoMediaMetadata())
    metadata.readSeratoObject("Serato BeatGrid", payload: Data([1, 0, 255, 255, 255, 255, 0]))
    #expect(metadata.beatGrid.isEmpty)
}
