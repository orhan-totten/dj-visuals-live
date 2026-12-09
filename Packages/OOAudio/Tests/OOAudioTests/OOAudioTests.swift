import OOAudio
import Testing

@Test func foundationContract() {
    let input = AudioInput(id: "tap", name: "Serato", kind: .processTap)
    #expect(input.kind == .processTap)
}
