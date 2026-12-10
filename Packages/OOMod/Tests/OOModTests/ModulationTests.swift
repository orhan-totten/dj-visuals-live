import OOCore
import OOMod
import Testing

private func time(_ milliseconds: UInt64) -> SignalTime {
    SignalTime(nanoseconds: milliseconds * 1_000_000)
}

private func tempo(_ beat: Double, at ms: UInt64) -> SignalSnapshot {
    var state = TempoState()
    state.source = .link
    state.bpm = 120
    state.beat = beat
    return SignalSnapshot(tempo: SignalSample(state, at: time(ms)))
}

@Test func slotLimitAndSignedDepthUseParameterRange() {
    let id: ParamID = "width"
    let matrix = ModulationMatrix(parameters: [Param(id: id, name: "Width", default: 10, min: 0, max: 20)])
    let add = ModSlot(sourceID: ModSource.constant(1).id, amount: 0.2)
    let subtract = ModSlot(sourceID: ModSource.constant(1).id, amount: -0.2)
    let values = matrix.evaluate(base: [.react: .scalar(0.5)],
                                 slots: [id: [add, add, subtract, add, add]], signals: .init(), at: time(0))
    #expect(values[id] == .scalar(14))
}

@Test func quantizedOnsetKeepsVelocityAndCompletesAttackRelease() {
    let matrix = ModulationMatrix()
    let slot = ModSlot(sourceID: ModSource.event(.snare).id, mode: .hit, attackMS: 100,
                       releaseMS: 200, quantizeToBeat: true)
    let hit = SignalSample(SignalEvent(.snare, strength: 0.8), at: time(100))
    func value(_ ms: UInt64, _ beat: Double, hits: [SignalSample<SignalEvent>] = []) -> ParamValue? {
        matrix.evaluate(base: [:], slots: [.shape: [slot]], signals: tempo(beat, at: ms),
                        controllerValues: [:], events: hits, at: time(ms))[.shape]
    }
    #expect(value(100, 0.2, hits: [hit]) == .scalar(0))
    #expect(value(400, 0.8, hits: [hit]) == .scalar(0))
    #expect(value(500, 1) == .scalar(0))
    #expect(value(550, 1.1) == .scalar(0.4))
    #expect(value(600, 1.2) == .scalar(0.8))
    #expect(value(700, 1.4) == .scalar(0.4))
    #expect(value(810, 1.62) == .scalar(0))
}

@Test func controllerAudioDeckAndMacroSources() {
    let matrix = ModulationMatrix()
    var audio = AudioFeatures()
    audio.inputEQ = 0.25
    audio.centroid = 0.75
    var decks = DeckState()
    decks.a.isPlaying = true
    decks.b.eqHigh = 0.875
    let midi = ModSource.midiCC(device: "device.with.dots", channel: 4, controller: 5)
    let axis = ModSource.gameAxis("left.x")
    let sources: [ParamID: ModSource] = [.shape: .band(.inputEQ), .density: .centroid,
                                        .edge: .deck(.a, .play), .speed: .deck(.b, .eqHigh),
                                        .tilt: midi, .fill: axis, .contrast: .macro(.trails)]
    let result = matrix.evaluate(base: [.trails: .scalar(0.125)], slots: sources.mapValues { [ModSlot(sourceID: $0.id)] },
                                 signals: .init(audio: .init(audio, at: time(0)), decks: .init(decks, at: time(0))),
                                 controllerValues: [midi.id: 0.5, axis.id: 0.625], at: time(0))
    #expect(result[.shape] == .scalar(0.25))
    #expect(result[.density] == .scalar(0.75))
    #expect(result[.edge] == .scalar(1))
    // EQ knobs read their distance from 12 o'clock: 0.875 is 0.375 off centre, so 0.75.
    #expect(result[.speed] == .scalar(0.75))
    #expect(result[.tilt] == .scalar(0.5))
    #expect(result[.fill] == .scalar(0.625))
    #expect(result[.contrast] == .scalar(0.125))
}

@Test func lfoShapesAndRates() {
    let values: [Float] = [0.5, 0.5, 0.25, 0.75, 1]
    for (shape, expected) in zip(LFO.Shape.allCases, values) {
        let lfo = LFO(shape, rate: .beats(.thirtyTwoBars))
        #expect(abs(lfo.value(beat: 32, elapsed: 0) - expected) < 0.0001)
        let id = ModSource.lfo(lfo).id
        #expect(ModSource(id: id)?.id == id)
    }
    let held = LFO(.sampleAndHold, rate: .beats(.sixteenth), seed: 42)
    let smooth = LFO(.smoothRandom, rate: .beats(.sixteenth), seed: 42)
    #expect(held.value(beat: 0, elapsed: 0) == held.value(beat: 0.125, elapsed: 0))
    #expect(held.value(beat: 0, elapsed: 0) != held.value(beat: 0.25, elapsed: 0))
    #expect(smooth.value(beat: 0.125, elapsed: 0) ==
            (held.value(beat: 0, elapsed: 0) + held.value(beat: 0.25, elapsed: 0)) / 2)
    #expect(LFO(.sawUp, rate: .hertz(2)).value(beat: nil, elapsed: 0.125) == 0.25)
}

@Test func curvesSmoothingAndReleaseScale() {
    let id: ParamID = "smoothing"
    let param = Param(id: id, name: "Smoothing", default: 0, min: 0, max: 1,
                      curve: .sCurve, smoothing: 1)
    let matrix = ModulationMatrix(parameters: [param])
    _ = matrix.evaluate(base: [:], slots: [:], signals: .init(), at: time(0))
    let result = matrix.evaluate(base: [id: .scalar(1)], slots: [:], signals: .init(), at: time(1_000))
    if case .scalar(let actual) = result[id] {
        #expect(abs(actual - 0.63212) < 0.00001)
    } else { Issue.record("Missing smoothed value") }
    #expect(abs(Modulation.controlPosition(Modulation.parameterValue(0.25, for: param), for: param) - 0.25) < 0.00001)

    let slot = ModSlot(sourceID: ModSource.event(.kick).id, releaseMS: 100)
    let hit = SignalSnapshot(event: .init(SignalEvent(.kick), at: time(2_000)))
    _ = matrix.evaluate(base: [.decay: .scalar(2)], slots: [.shape: [slot]], signals: hit, at: time(2_000))
    let decay = matrix.evaluate(base: [.decay: .scalar(2)], slots: [.shape: [slot]], signals: hit, at: time(2_100))
    #expect(decay[.shape] == .scalar(0.5))
}

@Test func randomizersTouchTheirOwnLookFields() {
    let param = Param(id: .shape, name: "Shape", default: 4, min: 2, max: 6)
    let palette = [PaletteColor(red: 1, green: 0, blue: 0)]
    let scenes = [
        SceneDescriptor(id: "a", name: "A", category: "", params: [param], modes: ["plain", "warp"]),
        SceneDescriptor(id: "b", name: "B", category: "", params: [param], modes: ["melt"]),
    ]
    let randomizer = LookRandomizer(scenes: scenes, palettes: [palette])
    let look = Look(scene: .init(sceneID: "a", mode: "plain", params: [.react: .scalar(0.75)]))
    var random = SystemRandomNumberGenerator()
    let shuffled = randomizer.randomized(look, kind: .shuffle, using: &random)
    #expect(shuffled.scene.sceneID == "b")
    #expect(shuffled.palette == palette)
    #expect(shuffled.scene.params[.react] == .scalar(0.75))
    let rolledScene = randomizer.randomized(look, kind: .scene, using: &random)
    #expect(rolledScene.scene.mode == "warp")
    #expect(rolledScene.scene.params[.react] == .scalar(0.75))
    #expect(rolledScene.palette.isEmpty)
    #expect(rolledScene.scene.params[.shape] != nil)
    let rolledLook = randomizer.randomized(look, kind: .look, using: &random)
    #expect(rolledLook.scene.mode == "plain")
    #expect(rolledLook.scene.params[.shape] == nil)
    #expect(rolledLook.scene.params[.brightness] != nil)
}
