import Foundation
import OOControl
import OOCore
import Testing

private func t(_ seconds: Double) -> SignalTime { SignalTime(nanoseconds: UInt64(seconds * 1e9)) }

/// Deterministic generator so choices are repeatable.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

private func preset(_ name: String, energy: Int? = nil, favourite: Bool = false, tags: [String] = []) -> Preset {
    Preset(name: name, look: Look(scene: SceneLook(sceneID: "smoke")), tags: tags, isFavourite: favourite, energyRating: energy)
}

/// Steps a 120 BPM clock (one bar = 2 s) through the auto-pilot, checking at every frame.
private func run(_ pilot: inout AutoPilot, from start: Double, seconds: Double, fps: Double = 30) -> [Int] {
    var fired: [Int] = []
    var time = start
    while time < start + seconds {
        let beats = time * 2
        let bar = Int(floor(beats / 4)) + 1
        let barPhase = beats / 4 - floor(beats / 4)
        if pilot.tick(at: t(time), bar: bar, barPhase: barPhase) { fired.append(bar) }
        time += 1 / fps
    }
    return fired
}

@Suite struct AutoPilotTests {
    @Test func everyEightBarsLandsOnPhraseDownbeats() {
        var pilot = AutoPilot(mode: .bars(.eight))
        let fired = run(&pilot, from: 0.5, seconds: 70)  // bars 1…35
        #expect(fired == [9, 17, 25, 33])
    }

    @Test func offNeverFires() {
        var pilot = AutoPilot(mode: .off)
        #expect(run(&pilot, from: 0, seconds: 40).isEmpty)
    }

    @Test func trackChangeWaitsForTheNextDownbeat() {
        var pilot = AutoPilot(mode: .trackChange)
        #expect(run(&pilot, from: 0, seconds: 3).isEmpty)
        pilot.receive(.trackChanged, at: t(3.1))
        let fired = run(&pilot, from: 3.1, seconds: 4)
        #expect(fired == [3], "bar 2 is under way at 3.1 s, so the change lands on bar 3")
        pilot.receive(.drop, at: t(8))
        #expect(run(&pilot, from: 8, seconds: 4).isEmpty, "drop events are ignored in track-change mode")
    }

    @Test func timerFiresWithoutATempo() {
        var pilot = AutoPilot(mode: .timer(5))
        var fired: [Double] = []
        for step in 0..<360 {
            let time = Double(step) / 30
            if pilot.tick(at: t(time), bar: nil) { fired.append(time) }
        }
        #expect(fired.count == 2)
        #expect(abs((fired.first ?? 0) - 5) < 0.05)
    }

    @Test func poolIsExhaustedBeforeRepeating() {
        let presets = (1...5).map { preset("P\($0)", energy: 3, favourite: true) }
        let library = PresetLibrary(entries: presets.map { PresetEntry($0, folder: "User") })
        var pilot = AutoPilot(mode: .bars(.four), pool: .favourites)
        pilot.energyAware = false
        var random = SeededRandom(state: 7)
        var current: UUID?
        var seen: [UUID] = []
        for _ in 0..<5 {
            let next = pilot.choosePreset(library: library, banks: PresetBanks(), current: current, audio: nil, using: &random)
            #expect(next != nil && next != current)
            seen.append(next!)
            current = next
        }
        #expect(Set(seen).count == 5, "every favourite played once before any repeats")
    }

    @Test func energyAwarePicksCalmLooksInBreakdownsAndBigOnesOnDrops() {
        let calm = preset("Calm", energy: 1)
        let mid = preset("Mid", energy: 3)
        let big = preset("Big", energy: 5)
        let library = PresetLibrary(entries: [calm, mid, big].map { PresetEntry($0, folder: "User") })
        var pilot = AutoPilot(mode: .drop, pool: .folder("User"))
        var random = SeededRandom(state: 1)
        var breakdown = AudioFeatures()
        breakdown.isBreakdown = true
        breakdown.isSilent = false
        #expect(pilot.choosePreset(library: library, banks: PresetBanks(), current: nil, audio: breakdown, using: &random) == calm.id)
        pilot.receive(.drop, at: t(1))
        _ = pilot.tick(at: t(1), bar: nil)
        #expect(pilot.choosePreset(library: library, banks: PresetBanks(), current: nil, audio: breakdown, using: &random) == big.id)
    }

    @Test func sceneShuffleNeverPicksTheCurrentScene() {
        let scenes = ["a", "b", "c"].map { SceneDescriptor(id: $0, name: $0, category: "test") }
        var pilot = AutoPilot(mode: .bars(.four))
        var random = SeededRandom(state: 3)
        var current = "a"
        for _ in 0..<9 {
            let next = pilot.chooseScene(scenes, current: current, using: &random)
            #expect(next != nil && next?.id != current)
            current = next?.id ?? current
        }
    }
}
