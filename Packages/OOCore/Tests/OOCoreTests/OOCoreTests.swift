import Dispatch
import Foundation
import OOCore
import Testing

@Test func presetRoundTrip() throws {
    let scene = SceneLook(sceneID: "canvas", mode: "clean", params: [.react: .scalar(0.7)],
                          modSlots: [.react: [ModSlot(sourceID: "audio.kick")]], assets: ["image": "hash"])
    let preset = Preset(name: "Warm Up", look: Look(scene: scene), tags: ["warm"])
    let encoded = try JSONEncoder().encode(preset)
    let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(json["schema"] as? Int == 1)
    #expect(try JSONDecoder().decode(Preset.self, from: encoded) == preset)

    var future = json
    future["schema"] = 2
    let futureData = try JSONSerialization.data(withJSONObject: future)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(Preset.self, from: futureData) }
}

@Test func signalChannelsKeepTheirOwnTimestamps() {
    let bus = SignalBus()
    #expect(bus.snapshot() == SignalSnapshot())

    var audio = AudioFeatures()
    audio.kick = 0.4
    let audioSample = SignalSample(audio, at: SignalTime(nanoseconds: 3))
    let tempoSample = SignalSample(TempoState(), at: SignalTime(nanoseconds: 2))
    let deckSample = SignalSample(DeckState(), at: SignalTime(nanoseconds: 4))
    let eventSample = SignalSample(SignalEvent(.drop, deck: .b), at: SignalTime(nanoseconds: 5))
    #expect(bus.publish(audio: audioSample))
    #expect(bus.publish(tempo: tempoSample))
    #expect(bus.publish(decks: deckSample))
    #expect(bus.publish(event: eventSample))
    #expect(!bus.publish(audio: SignalSample(AudioFeatures(), at: SignalTime(nanoseconds: 1))))
    #expect(bus.snapshot() == SignalSnapshot(audio: audioSample, tempo: tempoSample,
                                            decks: deckSample, event: eventSample))
}

@Test func concurrentReadersSeeCoherentAudioSamples() {
    let bus = SignalBus()
    let publications = 10_000
    DispatchQueue.concurrentPerform(iterations: 4) { worker in
        if worker == 0 {
            for index in 1...publications {
                var audio = AudioFeatures()
                audio.rms = Float(index)
                audio.peak = Float(index)
                bus.publish(audio: SignalSample(audio, at: SignalTime(nanoseconds: UInt64(index))))
            }
        } else {
            var previous = SignalSnapshot()
            for _ in 1...publications {
                let current = bus.snapshot(previous: previous)
                if let audio = current.audio {
                    #expect(audio.value.rms == audio.value.peak)
                    #expect(audio.value.rms == Float(audio.timestamp.nanoseconds))
                    #expect(audio.timestamp >= (previous.audio?.timestamp ?? audio.timestamp))
                }
                previous = current
            }
        }
    }
    #expect(bus.snapshot().audio?.timestamp.nanoseconds == UInt64(publications))
}
