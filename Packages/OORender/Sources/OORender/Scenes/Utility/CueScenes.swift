import Foundation
import Metal
import OOCore

public final class SolidScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "solid", name: "Solid", category: "Utility", params: [
        sceneSlider(.shape, "Palette Position", 0.64),
        sceneSlider(.fill, "Level", 0.65),
        sceneSlider(.contrast, "Kick Shift", 0.25),
    ])
    public var quality: Float = 1
    private let pipeline: W4bRenderPipeline
    private var state = W4bSceneState()

    public init(device: MTLDevice, library: MTLLibrary) throws {
        pipeline = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_solid")
    }

    public func resize(to: CGSize, scale: Float) {}
    public func update(context: FrameContext) { state.update(context, descriptor: Self.descriptor) }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        pipeline.fullscreen(into: commandBuffer, target: target, frame: state.frame)
    }
}

struct StrobeGate {
    private var priorTick: Double?
    private var lastPulse: SignalTime?
    private var pulseUntil = -Double.infinity

    mutating func level(time: SignalTime, beat: Double, bpm: Double, division: Int,
                        width: Float, kick: Float) -> Float {
        let frequency = bpm / 60 * Double(division)
        let stride = max(1, ceil(frequency / 3))
        let subdividedBeat = beat * Double(division)
        let tick = floor(subdividedBeat / stride)
        if priorTick != tick {
            priorTick = tick
            let sinceBoundary = (subdividedBeat - tick * stride) / frequency
            let duration = min(0.15, stride / frequency * Double(0.12 + 0.42 * width + 0.09 * kick))
            let sincePrevious = lastPulse.map { time.seconds - $0.seconds } ?? .infinity
            if sinceBoundary < duration, sincePrevious >= 1.0 / 3.0 {
                lastPulse = time
                pulseUntil = time.seconds + duration - sinceBoundary
            }
        }
        return time.seconds < pulseUntil ? 1 : 0
    }
}

public final class StrobeScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "strobe", name: "Strobe", category: "Utility", params: [
        sceneSlider(.speed, "Subdivision", 0.67),
        sceneSlider(.density, "Pulse Width", 0.4),
        sceneSlider(.fill, "Peak Level", 0.55),
        sceneSlider(.shape, "Palette Position", 1),
    ])
    public var quality: Float = 1
    private let pipeline: W4bRenderPipeline
    private var state = W4bSceneState()
    private var gate = StrobeGate()
    private var level: Float = 0

    public init(device: MTLDevice, library: MTLLibrary) throws {
        pipeline = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_strobe")
    }

    public func resize(to: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        state.update(context, descriptor: Self.descriptor)
        let frame = state.frame
        let division = 1 << Int((3 * frame.knobs.z).rounded())
        level = gate.level(time: context.time, beat: state.beat, bpm: Double(frame.tempo.x),
                           division: division, width: frame.knobs.w, kick: frame.audio.x)
    }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.detail.z = level
        pipeline.fullscreen(into: commandBuffer, target: target, frame: frame)
    }
}

public final class BlackScene: W4bQualityAdjustable {
    public static let descriptor = SceneDescriptor(id: "black", name: "Black", category: "Utility")
    public var quality: Float = 1

    public init(device: MTLDevice, library: MTLLibrary) throws {}

    public func resize(to: CGSize, scale: Float) {}
    public func update(context: FrameContext) {}

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = .clear
        attachment.storeAction = .store
        attachment.clearColor = MTLClearColorMake(0, 0, 0, 1)
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
    }
}
