import Foundation
import OOCore
@testable import OOSerato
import Testing

private func control(_ control: ControllerControl, _ deck: DeckID?, _ value: Float) -> ControllerInput {
    ControllerInput(.init(control, deck: deck), value: value)
}

@Test func clubMixerWithoutPlayButtonsFollowsFadersAcrossFourChannels() {
    // CDJs into a DJM: faders on all four channels, no play controls.
    var model = DeckStateModel()
    _ = model.setController(transport: [], faders: Set(DeckID.allCases))
    #expect(model.hasController)
    #expect(DeckID.allCases.allSatisfy { model.state[deck: $0].isPlaying })
    _ = model.consume(control(.crossfader, nil, 0.5))
    #expect(model.consume(control(.channelFader, .c, 1)) == [.liveDeckChanged(.c)])
    #expect(model.state.mixPosition == 0)
    _ = model.consume(control(.channelFader, .d, 1))
    #expect(model.state.transitionActive)
    #expect(abs(model.state.mixPosition - 0.5) < 0.001)
    // Pull channel 3 down: channel 4 is live and the mix is fully on the right.
    #expect(model.consume(control(.channelFader, .c, 0)) == [.liveDeckChanged(.d)])
    #expect(model.state.mixPosition == 1)
    // A play message from a stray device does not stop an always-playing channel.
    _ = model.consume(control(.play, .d, 0))
    #expect(model.state.d.isPlaying)
}

@Test func crossfaderAssignMovesAChannelBetweenSidesAndThru() {
    var model = DeckStateModel()
    _ = model.setController(transport: [], faders: Set(DeckID.allCases))
    #expect(model.state.lookSide(of: .c) == .left && model.state.lookSide(of: .d) == .right)
    _ = model.consume(control(.channelFader, .a, 1))
    _ = model.consume(control(.crossfader, nil, 1))
    // Channel 1 sits on the left, so with the crossfader hard right it is silent.
    #expect(model.state.liveDeck == nil)
    // Switch channel 1 to THRU: it bypasses the crossfader and is heard.
    _ = model.consume(control(.crossfaderAssign, .a, 0.5))
    #expect(model.state.a.side == .thru)
    #expect(model.state.liveDeck == .a)
    #expect(model.state.lookSide(of: .a) == .left)
    // Assign it to the right side: still heard, and it now drives the right-hand look.
    _ = model.consume(control(.crossfaderAssign, .a, 1))
    #expect(model.state.a.side == .right)
    #expect(model.state.lookSide(of: .a) == .right)
    #expect(model.state.mixPosition == 1)
}

@Test func historyRowsForDecksThreeAndFourMapToChannelsCAndD() throws {
    var model = DeckStateModel(liveBeats: 0)
    _ = model.setController(transport: [], faders: Set(DeckID.allCases))
    let track = SeratoTrack(deck: .d, title: "Four", artist: "")
    let update = SessionUpdate(file: URL(fileURLWithPath: "/1.session"), entry: SessionEntry(row: 1, track: track))
    _ = model.consumeHistory([update])
    #expect(model.nowPlaying[.d] == track)
    #expect(model.consume(control(.channelFader, .d, 1)).contains(.trackLive(track)))
}

@Test func djmProfileReadsChannelsThreeAndFourAndAssignSwitches() throws {
    let djm = try #require(try ControllerProfile.bundledProfiles().first { $0.id == "djm-900nxs2" })
    let faders = Set(djm.bindings.filter { $0.target.control == .channelFader }.compactMap(\.target.deck))
    #expect(faders == Set(DeckID.allCases))
    let assigns = djm.bindings.filter { $0.target.control == .crossfaderAssign }
    #expect(assigns.count == 4)
}
