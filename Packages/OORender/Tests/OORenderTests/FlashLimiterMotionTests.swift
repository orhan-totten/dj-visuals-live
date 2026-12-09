import Metal
import OOCore
import Testing
@testable import OORender

/// Regression: the strict limiter used to freeze the whole frame on ordinary motion, which made
/// the output update only a few times a second. Moving scenes with kick pulses must keep moving.
@Suite struct FlashLimiterMotionTests {
    @Test(arguments: ["smoke", "kaleid", "dive", "flow", "geometry", "lattice"])
    func ordinaryMotionIsNotLimited(sceneID: String) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let pipelines = try RenderPipelines(device: device)
        let scene = try SceneFactory(device: device).make(sceneID: sceneID)
        let queue = try #require(device.makeCommandQueue())
        let (width, height) = (320, 180)
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderFormat.programPixelFormat, width: width, height: height, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead, .shaderWrite]
        description.storageMode = .shared
        let target = try #require(device.makeTexture(descriptor: description))
        var effects = GlobalEffects()
        effects.trails = 0.3
        effects.heat = 0.3
        effects.kickFlash = 0.15
        let graph = try MetalFrameGraph(pipelines: pipelines, program: RenderLook(a: RenderScene(scene), effects: effects))
        graph.flashLimitMode = .strict
        graph.resize(to: CGSize(width: width, height: height), scale: 1)

        var limited = 0, frozen = 0
        var previous: [UInt8]?
        let frames = 240
        for index in 0..<frames {
            let seconds = 1 + Double(index) / 120
            let time = SignalTime(nanoseconds: UInt64(seconds * 1e9))
            var tempo = TempoState()
            tempo.bpm = 128; tempo.source = .link; tempo.beat = seconds * 128 / 60
            var audio = AudioFeatures()
            let phase = tempo.beat - floor(tempo.beat)
            audio.kick = Float(max(0, 1 - phase * 4))
            audio.rms = 0.5; audio.bass = 0.6; audio.sub = audio.kick
            let signals = SignalSnapshot(audio: SignalSample(audio, at: time), tempo: SignalSample(tempo, at: time))
            let context = FrameContext(signals: signals, params: [:], time: time, beat: tempo.beat, palette: [], assets: [:])
            let command = try #require(queue.makeCommandBuffer())
            graph.encode(context: context, into: command, target: target)
            command.commit()
            command.waitUntilCompleted()
            if index < 30 { continue }  // let feedback settle
            if graph.completedStatus().flashLimiterActive { limited += 1 }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            if bytes == previous { frozen += 1 }
            previous = bytes
        }
        let measured = frames - 30
        #expect(limited * 10 <= measured, "\(sceneID): limiter active on \(limited)/\(measured) frames")
        #expect(frozen * 20 <= measured, "\(sceneID): \(frozen)/\(measured) frames identical to the last")
    }
}
