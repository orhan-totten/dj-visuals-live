import Metal
import OOCore
@testable import OORender
import Testing

@Test func objectMeshPreparation() throws {
    let a = SIMD3<Float>(10, 20, 30)
    let b = SIMD3<Float>(12, 20, 30)
    let c = SIMD3<Float>(10, 22, 30)
    // An unused outlier must stay outside the bounds calculation.
    let geometry = try ObjectGeometry(positions: [a, b, c, SIMD3(8000, 1, 1)], indices: [0, 1, 2])
    #expect(geometry.vertices.count == 3)
    #expect(geometry.vertices[0].position.x < -0.7)
    #expect(geometry.vertices[1].position.x > 0.7)
    #expect(geometry.vertices[0].normal == SIMD4(0, 0, 1, 0))
    #expect(geometry.dust.count == 7_500)
    #expect(Set(geometry.voxels).count == geometry.voxels.count)
    #expect(geometry.voxels.count > 30)
    #expect(throws: AssetSceneError.self) {
        try ObjectGeometry(positions: [a, b, c], indices: [0, 1, 3])
    }
    #expect(throws: AssetSceneError.self) {
        try ObjectGeometry(positions: [a, b, c], indices: [0, 0, 1])
    }
}

@Test func shaderUniformsAndISFInputs() {
    let time = SignalTime(nanoseconds: 1_000_000_000)
    var audio = AudioFeatures()
    audio.rms = 0.23
    audio.bass = 0.36
    audio.lowMid = 0.5
    audio.vocal = 1
    audio.presence = 0.5
    audio.hatsAir = 0.25
    audio.kick = 0.1
    audio.snareBody = 0.3
    audio.build = 0.81
    var tempo = TempoState()
    tempo.beatPhase = 0.25
    tempo.barPhase = 0.75
    tempo.bpm = 124
    let context = FrameContext(
        signals: SignalSnapshot(audio: SignalSample(audio, at: time),
                                tempo: SignalSample(tempo, at: time),
                                event: SignalSample(SignalEvent(.kick, strength: 0.8), at: time)),
        params: ["scale": .scalar(4), "toggle": .toggle(true), "option": .scalar(9), .react: .scalar(0.5)],
        time: time
    )
    var uniforms = ShaderUniforms()
    uniforms.updateSignals(context)
    #expect(uniforms.audioLevel == 0.23)
    #expect(uniforms.bass == 0.36)
    #expect(uniforms.mid == 0.75)
    #expect(uniforms.high == 0.375)
    #expect(uniforms.kick == 0.8)
    #expect(uniforms.reaction == 0.4)
    #expect(uniforms.snare == 0.3)
    #expect(uniforms.hat == 0.25)
    #expect(uniforms.build == 0.81)
    #expect(uniforms.beatPhase == 0.25)
    #expect(uniforms.barPhase == 0.75)
    #expect(uniforms.bpm == 124)
    #expect(ShaderInput.float(sceneParam("scale", "Scale", 0.32)).value(in: context).x == 1)
    #expect(ShaderInput.boolean(sceneParam("toggle", "Toggle", 0)).value(in: context).x == 1)
    let choice = Param(id: "option", name: "Option", default: 1, min: 1, max: 10)
    #expect(ShaderInput.choice(choice, values: [1, 3, 10]).value(in: context).x == 10)
    #expect(MemoryLayout<ShaderUniforms>.offset(of: \.renderSize) == 80)
    #expect(MemoryLayout<ShaderUniforms>.offset(of: \.audioLevel) == 96)
    #expect(MemoryLayout<ShaderUniforms>.offset(of: \.frameIndex) == 152)
    #expect(MemoryLayout<ShaderUniforms>.stride == 160)
}
