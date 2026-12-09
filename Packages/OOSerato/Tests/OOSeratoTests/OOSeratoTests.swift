import OOSerato
import Testing

@Test func foundationContract() {
    let track = SeratoTrack(deck: .a, title: "Fixture", artist: "On One")
    #expect(track.deck == .a)
    #expect(track.file == nil)
}
