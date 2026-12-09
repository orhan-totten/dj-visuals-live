import Foundation
import OOCore
import OOSerato
import OOSim
import Testing

@Test func foundationContract() {
    let cue = SimulatorCue(seconds: 32, crossfader: 0.5)
    #expect(cue.seconds == 32)
    #expect(cue.crossfader == 0.5)
}

@Test func simulatedKickPeaksTwicePerSecond() {
    let simulator = PulseSimulator(start: SignalTime(nanoseconds: 1_000_000_000))
    let first = simulator.sample(at: SignalTime(nanoseconds: 1_000_000_000))
    let trough = simulator.sample(at: SignalTime(nanoseconds: 1_250_000_000))
    let next = simulator.sample(at: SignalTime(nanoseconds: 1_500_000_000))
    #expect(first.value.kick == 1)
    #expect(trough.value.kick == 0)
    #expect(next.value.kick == 1)
    #expect(next.timestamp.nanoseconds == 1_500_000_000)
}

@Test func sessionFilesRoundTripThroughTheSeratoReader() throws {
    let start = Date(timeIntervalSince1970: 1_760_000_000)
    let rows = [
        SessionFileWriter.Row(track: SimTrack(deck: .a, title: "Night Drive", artist: "OOSim", genre: "House", bpm: 124,
                                              key: "8A", file: "/Music/night.mp3"), startedAt: start),
        SessionFileWriter.Row(track: SimTrack(deck: .b, title: "Sunrise Tool", artist: "Ünïcode", bpm: 126),
                              startedAt: start.addingTimeInterval(240), ejected: true),
    ]
    let entries = SessionHistoryReader().readEntries(from: SessionFileWriter().encode(rows))
    #expect(entries.count == 2)
    #expect(entries[0].row == 1)
    #expect(entries[0].track.deck == .a)
    #expect(entries[0].track.title == "Night Drive")
    #expect(entries[0].track.genre == "House")
    #expect(entries[0].track.bpm == 124)
    #expect(entries[0].track.key == "8A")
    #expect(entries[0].track.file?.path == "/Music/night.mp3")
    #expect(entries[0].track.startedAt == start)
    #expect(entries[1].track.deck == .b)
    #expect(entries[1].track.artist == "Ünïcode")
    #expect(entries[1].ejected)
}

@Test func scenarioTimelineUsesBarsAndExpandsRamps() throws {
    let json = """
    {"profile": "ddj-flx4", "bpm": 120, "events": [
      {"bar": 2, "play": "b"},
      {"at": 0, "crossfader": 0},
      {"at": 4, "crossfade": {"to": 1, "seconds": 1}},
      {"at": 0, "load": {"deck": "a", "title": "T", "artist": "A"}}
    ]}
    """
    let scenario = try JSONDecoder().decode(SimScenario.self, from: Data(json.utf8))
    let timeline = scenario.timeline()
    #expect(timeline.first?.step == .crossfader(0), "same-time events keep file order")
    #expect(timeline[1].step == .load(SimTrack(deck: .a, title: "T", artist: "A")))
    #expect(timeline.contains { $0.seconds == 2 && $0.step == .play(.b) }, "bar 2 at 120 BPM is 2 s")
    let ramp = timeline.filter { if case .crossfader = $0.step { $0.seconds > 4 } else { false } }
    #expect(ramp.count == 30)
    #expect(ramp.last?.step == .crossfader(1))
    #expect(abs((ramp.last?.seconds ?? 0) - 5) < 0.001)
    let example = try JSONDecoder().decode(SimScenario.self, from: JSONEncoder().encode(SimScenario.example))
    #expect(example == SimScenario.example)
}
