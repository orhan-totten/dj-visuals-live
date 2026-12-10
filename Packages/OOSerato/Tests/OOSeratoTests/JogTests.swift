import Foundation
import OOCore
@testable import OOSerato
import Testing

@Test func jogTicksDecodeInBothEncodings() throws {
    let pioneer = try ControllerProfile(id: "p", name: "P", verification: .unverified, bindings: [
        ControllerBinding(address: .init(kind: .cc, channel: 0, number: 34), target: .init(.jog, deck: .a), behavior: .relative),
        ControllerBinding(address: .init(kind: .cc, channel: 0, number: 33), target: .init(.jog, deck: .a), behavior: .relative),
        ControllerBinding(address: .init(kind: .cc, channel: 1, number: 6), target: .init(.jog, deck: .b),
                          behavior: .twosComplement),
    ])
    var mapper = ControllerMapper(profile: pioneer)
    func ticks(_ bytes: [UInt8]) -> Float? { ControllerMIDIMessage(bytes).flatMap { mapper.consume($0) }?.delta }
    #expect(ticks([0xB0, 34, 67]) == 3)
    #expect(ticks([0xB0, 33, 62]) == -2)
    #expect(ticks([0xB0, 34, 64]) == nil)
    #expect(ticks([0xB1, 6, 1]) == 1)
    #expect(ticks([0xB1, 6, 125]) == -3)
}

private func at(_ seconds: Double) -> SignalTime { SignalTime(nanoseconds: UInt64(seconds * 1_000_000_000)) }

@Test func jogSpeedFollowsTheWheelAndFadesWhenItStops() {
    var model = DeckStateModel()
    _ = model.setController(transport: [.a, .b], faders: [.a, .b])
    let start = at(100)
    // A steady forward spin: 4 ticks every 10 ms = 400 ticks a second = full speed.
    for step in 0..<10 {
        _ = model.consume(ControllerInput(.init(.jog, deck: .a), value: 0, delta: 4),
                          at: at(start.seconds + Double(step) * 0.01))
    }
    let last = start.seconds + 0.09
    #expect(model.state.a.jogSpeed(at: last) > 0.9)
    #expect(model.state.a.jogSpeed(at: last + 0.1) > 0.4)
    #expect(model.state.a.jogSpeed(at: last + 0.25) == 0)
    // Backwards scratch reads negative; deck B is untouched.
    _ = model.consume(ControllerInput(.init(.jog, deck: .a), value: 0, delta: -2), at: at(last + 1))
    #expect(model.state.a.jogSpeed(at: last + 1) < 0)
    #expect(model.state.b.jogSpeed(at: last + 1) == 0)
}

@Test func bundledProfilesMapJogWheelsWhereTheControllerHasThem() throws {
    let profiles = try ControllerProfile.bundledProfiles()
    for id in ["ddj-flx4", "ddj-sb3", "ddj-rev1", "ddj-rev5", "ddj-1000srt", "xdj-rx3", "mixtrack-pro-fx", "rane-one", "mc7000"] {
        let profile = try #require(profiles.first { $0.id == id })
        let decks = Set(profile.bindings.filter { $0.target.control == .jog }.compactMap(\.target.deck))
        // The MC7000 is a four-deck controller.
        #expect(decks == (id == "mc7000" ? Set(DeckID.allCases) : [.a, .b]), "\(id)")
    }
}

@Test func centreDetentsReadExactlyNeutralAndEndsStillReachTheLimits() throws {
    let profile = try #require(try ControllerProfile.bundledProfiles().first { $0.id == "mc7000" })
    var mapper = ControllerMapper(profile: profile)
    func read(_ bytes: [UInt8]) -> Float? { ControllerMIDIMessage(bytes).flatMap { mapper.consume($0) }?.value }
    // Low EQ on deck 1 is CC 25: 63 and 64 (the detent) are both exactly the middle.
    #expect(read([0xB0, 25, 64]) == 0.5)
    #expect(read([0xB0, 25, 63]) == 0.5)
    #expect(read([0xB0, 25, 0]) == 0)
    #expect(read([0xB0, 25, 127]) == 1)
    #expect((read([0xB0, 25, 66]) ?? 0) > 0.5)
    // Pitch centre is no change at all.
    var model = DeckStateModel()
    _ = model.consume(ControllerInput(.init(.pitch, deck: .a), value: try #require(read([0xB0, 9, 64]))))
    #expect(model.state.a.pitch == 0)
    // Channel faders are not centred: halfway stays halfway.
    let fader = try #require(read([0xB0, 28, 64]))
    #expect(abs(fader - 64.0 / 127) < 0.0001)
    // Decks 3 and 4 are mapped on MIDI channels 3 and 4.
    let decks = Set(profile.bindings.filter { $0.target.control == .channelFader }.compactMap(\.target.deck))
    #expect(decks == Set(DeckID.allCases))
}
