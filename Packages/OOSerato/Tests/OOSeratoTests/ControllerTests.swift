import Foundation
import OOCore
import Testing
@testable import OOSerato

@Test func bundledProfilesDecodeAndHandlePublishedAddresses() throws {
    let profiles = try ControllerProfile.bundledProfiles()
    #expect(Set(profiles.map(\.id)) == ["ddj-flx4", "ddj-sb3", "ddj-rev1", "ddj-1000srt", "rane-one", "mixtrack-pro-fx", "mc7000", "ddj-rev5", "ddj-rev7", "xdj-rx3", "djm-900nxs2"])
    #expect(profiles.allSatisfy { $0.verification == .unverified && $0.bindings.count >= 11 })
    #expect(profiles.filter { $0.id != "djm-900nxs2" }.allSatisfy { $0.bindings.count >= 19 })

    let profile = try #require(profiles.first { $0.id == "ddj-flx4" })
    var mapper = ControllerMapper(profile: profile)
    func send(_ bytes: [UInt8]) throws -> ControllerInput? {
        mapper.consume(try #require(ControllerMIDIMessage(bytes)))
    }
    #expect(try send([0xb6, 0x1f, 127]) == ControllerInput(.init(.crossfader), value: 1))
    #expect(try send([0x90, 0x0b, 127]) == ControllerInput(.init(.play, deck: .a), value: 1, toggles: true))
    #expect(try send([0x90, 0x0b, 127]) == nil)
    #expect(try send([0x80, 0x0b, 50]) == nil)
    #expect(try send([0x90, 0x0b, 127]) != nil)
    #expect(try send([0x99, 0x01, 100]) == ControllerInput(.init(.pad, deck: .b, pad: 2), value: 1))
    #expect(try send([0x99, 0x01, 0]) == ControllerInput(.init(.pad, deck: .b, pad: 2), value: 0))

    let mc7000 = try #require(profiles.first { $0.id == "mc7000" })
    var denon = ControllerMapper(profile: mc7000)
    #expect(denon.consume(try #require(ControllerMIDIMessage([0xbf, 0x08, 127]))) == ControllerInput(.init(.crossfader), value: 1))
    #expect(denon.consume(try #require(ControllerMIDIMessage([0x95, 0x14, 100])))?.target == .init(.pad, deck: .b, pad: 1))
    #expect(ControllerMIDIMessage([0xe0, 0, 64])?.value == 8192)

    // Addresses below come from the official Pioneer DJ / AlphaTheta MIDI message lists.
    func first(_ id: String, _ bytes: [UInt8]) throws -> ControllerInput? {
        var m = ControllerMapper(profile: try #require(profiles.first { $0.id == id }))
        return m.consume(try #require(ControllerMIDIMessage(bytes)))
    }
    #expect(try first("ddj-rev7", [0x90, 0x0b, 127])?.target == .init(.play, deck: .a))
    #expect(try first("ddj-rev7", [0x99, 0x07, 127])?.target == .init(.pad, deck: .b, pad: 8))
    #expect(try first("ddj-rev5", [0x91, 0x0d, 127])?.target == .init(.jogTouch, deck: .b))
    #expect(try first("ddj-rev5", [0xb6, 0x18, 64])?.target == .init(.filter, deck: .b))
    #expect(try first("xdj-rx3", [0xb4, 0x0b, 127]) == ControllerInput(.init(.crossfader), value: 1))
    #expect(try first("xdj-rx3", [0xb4, 0x09, 0])?.target == .init(.eqLow, deck: .b))
    #expect(try first("xdj-rx3", [0x90, 0x00, 127])?.target == .init(.play, deck: .a))
    #expect(try first("xdj-rx3", [0x96, 0x02, 127])?.target == .init(.pad, deck: .b, pad: 3))
    #expect(try first("djm-900nxs2", [0xb0, 0x12, 127]) == ControllerInput(.init(.channelFader, deck: .b), value: 1))
    #expect(try first("djm-900nxs2", [0xb0, 0x04, 0])?.target == .init(.eqLow, deck: .a))
    #expect(try first("djm-900nxs2", [0xb0, 0x05, 64])?.target == .init(.filter, deck: .a))
    #expect(ControllerMIDIMessage([0xb0, 0x80, 0]) == nil)
}

@Test func learnCapturesRangeAndDirectionAndExportsSchemaOne() throws {
    var learn = ControllerLearn()
    #expect(learn.currentStep?.target == ControllerTarget(.crossfader))
    #expect(throws: ControllerLearn.LearnError.noInput) { try learn.finishStep() }
    for value: UInt8 in [115, 64, 18] {
        learn.observe(try #require(ControllerMIDIMessage([0xb0, 31, value])))
        learn.observe(try #require(ControllerMIDIMessage([0xb0, 63, value])))
    }
    try learn.finishStep()
    #expect(learn.bindings.first?.address.number == 31)
    #expect(learn.bindings.first?.min == 18)
    #expect(learn.bindings.first?.max == 115)
    #expect(learn.bindings.first?.inverted == true)
    learn.skipStep()
    learn.observe(try #require(ControllerMIDIMessage([0x90, 11, 127])))
    try learn.finishStep()
    #expect(learn.bindings.last?.behavior == .toggle)
    while learn.currentStep != nil { learn.skipStep() }
    let learned = try learn.profile(id: "custom", name: "Booth")
    let encoded = try JSONEncoder().encode(learned)
    #expect(try JSONDecoder().decode(ControllerProfile.self, from: encoded) == learned)
}

@Test(arguments: [
    MixCase(playingA: true, playingB: true, a: 1, b: 1, x: 0, live: .a, mix: 0, overlap: false),
    MixCase(playingA: true, playingB: true, a: 1, b: 1, x: 1, live: .b, mix: 1, overlap: false),
    MixCase(playingA: true, playingB: true, a: 1, b: 1, x: 0.5, live: .a, mix: 0.5, overlap: true),
    MixCase(playingA: true, playingB: true, a: 0.25, b: 0.75, x: 0.5, live: .b, mix: 0.75, overlap: true),
    MixCase(playingA: false, playingB: true, a: 1, b: 1, x: 0.25, live: .b, mix: 1, overlap: false),
    MixCase(playingA: true, playingB: false, a: 0, b: 1, x: 0.25, live: nil, mix: 0.25, overlap: false),
])
func deckAudibility(_ fixture: MixCase) {
    var model = DeckStateModel(hasController: true)
    _ = model.consume(control(.crossfader, nil, fixture.x))
    _ = model.consume(control(.channelFader, .a, fixture.a))
    _ = model.consume(control(.channelFader, .b, fixture.b))
    _ = model.consume(control(.play, .a, fixture.playingA ? 1 : 0))
    _ = model.consume(control(.play, .b, fixture.playingB ? 1 : 0))
    #expect(model.state.liveDeck == fixture.live)
    #expect(abs(model.state.mixPosition - fixture.mix) < 0.0001)
    #expect(model.state.transitionActive == fixture.overlap)
}

struct MixCase: Sendable {
    let playingA: Bool
    let playingB: Bool
    let a: Float
    let b: Float
    let x: Float
    let live: DeckID?
    let mix: Float
    let overlap: Bool
}

@Test func trackLiveRequiresAContinuousStreakAndFiresOncePerLoad() {
    var model = DeckStateModel(liveBeats: 8, hasController: true)
    let a = SeratoTrack(deck: .a, title: "X", artist: "Artist", comment: "#vis:sunset")
    let b = SeratoTrack(deck: .b, title: "Y", artist: "")
    _ = model.advance(toBeat: 0)
    _ = model.consume(control(.channelFader, .a, 1))
    _ = model.consume(control(.channelFader, .b, 1))
    _ = model.consume(control(.play, .a, 1))
    _ = model.consume(control(.play, .b, 1))
    _ = model.consume(control(.crossfader, nil, 0))
    let history = [update(a, row: 1), update(b, row: 2)]
    #expect(model.consumeHistory(history) == [.trackChanged(deck: .a, track: a), .trackChanged(deck: .b, track: b)])
    #expect(model.advance(toBeat: 7).isEmpty)
    #expect(model.consume(control(.crossfader, nil, 1)) == [.liveDeckChanged(.b)])
    _ = model.advance(toBeat: 10)
    #expect(model.consume(control(.crossfader, nil, 0)) == [.liveDeckChanged(.a)])
    #expect(model.advance(toBeat: 17.9).isEmpty)
    #expect(model.advance(toBeat: 18) == [.trackLive(a)])
    #expect(model.consumeHistory(history).isEmpty)
    #expect(model.advance(toBeat: 19).isEmpty)
    let ejected = SessionUpdate(file: history[0].file, entry: SessionEntry(row: 1, track: a, ejected: true))
    #expect(model.consumeHistory([ejected]) == [.trackChanged(deck: .a, track: nil)])
    #expect(model.nowPlaying[.a] == nil)
}

@Test func historyOnlyUsesNewestTrackAndEqUsesHysteresis() {
    var model = DeckStateModel()
    let a = SeratoTrack(deck: .a, title: "First", artist: "")
    let b = SeratoTrack(deck: .b, title: "Second", artist: "")
    let history = [update(a, row: 1), update(b, row: 2)]
    #expect(model.consumeHistory(history).filter {
        if case .trackLive = $0 { return true }
        return false
    } == [.trackLive(b)])
    #expect(model.consumeHistory([history[1]]).isEmpty)
    _ = model.setControllerAvailable(true)
    _ = model.consume(control(.channelFader, .a, 1))
    _ = model.consume(control(.play, .a, 1))
    #expect(model.consume(control(.eqLow, .a, 0.09)) == [.eqKill(deck: .a, killed: true)])
    #expect(model.consume(control(.eqLow, .a, 0.12)).isEmpty)
    #expect(model.consume(control(.eqLow, .a, 0.16)) == [.eqKill(deck: .a, killed: false)])
    #expect(model.consume(control(.eqLow, .b, 0)).isEmpty)
}

private func control(_ control: ControllerControl, _ deck: DeckID?, _ value: Float) -> ControllerInput {
    ControllerInput(.init(control, deck: deck), value: value)
}

private func update(_ track: SeratoTrack, row: UInt32) -> SessionUpdate {
    SessionUpdate(file: URL(fileURLWithPath: "/1.session"), entry: SessionEntry(row: row, track: track))
}

@Test func profilesMatchTheirCoreMIDIDeviceNames() throws {
    let profiles = try ControllerProfile.bundledProfiles()
    func match(_ name: String) -> String? { profiles.first { $0.matches(deviceName: name) }?.id }
    #expect(match("DDJ-FLX4") == "ddj-flx4")
    #expect(match("Pioneer DDJ-1000SRT MIDI") == "ddj-1000srt")
    #expect(match("Rane ONE") == "rane-one")
    #expect(match("Numark Mixtrack Pro FX") == "mixtrack-pro-fx")
    #expect(match("DDJ-SB3") == "ddj-sb3")
    #expect(match("DENON DJ MC7000") == "mc7000")
    #expect(match("Denon MC7000 MIDI") == "mc7000")
    #expect(match("DDJ-REV5") == "ddj-rev5")
    #expect(match("DDJ-REV7") == "ddj-rev7")
    #expect(match("DDJ-REV1") == "ddj-rev1")
    #expect(match("XDJ-RX3") == "xdj-rx3")
    #expect(match("DJM-900NXS2") == "djm-900nxs2")
    #expect(match("IAC Driver Bus 1") == nil)
    #expect(match("Launchpad Mini") == nil)
}
