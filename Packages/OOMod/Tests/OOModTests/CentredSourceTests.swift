import OOCore
import OOMod
import Testing

@Test func centredDeckKnobsGiveNothingAtTwelveOClock() {
    var decks = DeckState()
    decks.a.eqLow = 0.5
    decks.a.filter = 0
    decks.a.eqHigh = 1
    let now = SignalTime(nanoseconds: 1_000_000_000)
    let snapshot = SignalSnapshot(decks: SignalSample(decks, at: now))
    let id: ParamID = "level"
    func level(_ control: ModSource.DeckControl) -> Float? {
        let matrix = ModulationMatrix(parameters: [Param(id: id, name: "Level", default: 0, min: 0, max: 1)])
        let slot = ModSlot(sourceID: ModSource.deck(.a, control).id, amount: 1)
        guard case .scalar(let value) = matrix.evaluate(base: [:], slots: [id: [slot]], signals: snapshot, at: now)[id]
        else { return nil }
        return value
    }
    #expect(level(.eqLow) == 0)
    #expect(level(.filter) == 1)
    #expect(level(.eqHigh) == 1)
}
