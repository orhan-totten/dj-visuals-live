import Foundation
import Metal
import OOCore

public protocol W4bProceduralStyle {
    static var descriptor: SceneDescriptor { get }
}

public final class W4bProceduralScene<Style: W4bProceduralStyle>: W4bQualityAdjustable {
    public static var descriptor: SceneDescriptor { Style.descriptor }
    public var quality: Float = 1

    private let device: MTLDevice
    private let draw: W4bRenderPipeline
    private let present: W4bRenderPipeline?
    private let raymarch: Bool
    private var state = W4bSceneState()
    private var workingTexture: MTLTexture?

    public init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        let id = Self.descriptor.id
        draw = try W4bRenderPipeline(device: device, library: library, fragment: "w4b_\(id)")
        raymarch = id == "bulb" || id == "lattice"
        present = raymarch || id == "smoke"
            ? try W4bRenderPipeline(device: device, library: library, fragment: "w4b_present")
            : nil
    }

    public func resize(to: CGSize, scale: Float) {
        // The compositor's actual target already includes its render scale.
    }

    public func update(context: FrameContext) { state.update(context, descriptor: Self.descriptor) }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        var frame = state.frame
        frame.motion.w = sceneUnit(quality, fallback: 1)
        guard let present else {
            draw.fullscreen(into: commandBuffer, target: target, frame: frame)
            return
        }

        let tier = (frame.motion.w * 4).rounded(.down) / 4
        let shortEdge = Float(min(target.width, target.height))
        let longEdge = Float(max(target.width, target.height))
        let edgeLimit = raymarch ? 208 + 224 * tier : 288 + 432 * tier
        let scale = min(1, edgeLimit / shortEdge, edgeLimit * (16 / 9) / longEdge)
        let width = max(1, Int((Float(target.width) * scale).rounded()))
        let height = max(1, Int((Float(target.height) * scale).rounded()))
        if workingTexture?.width != width || workingTexture?.height != height {
            workingTexture = try? w4bTexture("W4b procedural surface", device: device, format: .rgba16Float,
                                              width: width, height: height, usage: [.shaderRead, .renderTarget])
        }
        guard let workingTexture else {
            // Retain the scene at its minimum shader cost if an offscreen allocation fails.
            frame.motion.w = 0
            draw.fullscreen(into: commandBuffer, target: target, frame: frame)
            return
        }
        draw.fullscreen(into: commandBuffer, target: workingTexture, frame: frame)
        present.encode(into: commandBuffer, target: target) { encoder in
            encoder.setFragmentTexture(workingTexture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}

public typealias SmokeScene = W4bProceduralScene<SmokeStyle>
public enum SmokeStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "smoke", name: "Smoke", category: "Generative", params: [
        sceneSlider(.shape, "Warp", 0.52),
        sceneSlider(.complexity, "Turbulence", 0.58),
        sceneSlider(.speed, "Drift", 0.42),
        sceneSlider(.density, "Vapor", 0.54),
        sceneSlider(.fill, "Bloom", 0.48),
    ])
}

public typealias BulbScene = W4bProceduralScene<BulbStyle>
public enum BulbStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "bulb", name: "Bulb", category: "Generative", params: [
        sceneSlider(.shape, "Power", 0.57),
        sceneSlider(.complexity, "Orbit Detail", 0.64),
        sceneSlider(.speed, "Rotation", 0.40),
        sceneSlider(.tilt, "Camera Tilt", 0.40),
        sceneSlider(.edge, "Rim Light", 0.72),
    ])
}

public typealias LatticeScene = W4bProceduralScene<LatticeStyle>
public enum LatticeStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "lattice", name: "Lattice", category: "Generative", params: [
        sceneSlider(.shape, "Box Fold", 0.47),
        sceneSlider(.complexity, "Recursion", 0.49),
        sceneSlider(.speed, "Orbit", 0.32),
        sceneSlider(.density, "Module Spacing", 0.55),
        sceneSlider(.edge, "Inlay", 0.67),
    ])
}

public typealias KaleidScene = W4bProceduralScene<KaleidStyle>
public enum KaleidStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "kaleid", name: "Kaleid", category: "Generative", params: [
        sceneSlider(.shape, "Petals", 0.48),
        sceneSlider(.complexity, "Folds", 0.66),
        sceneSlider(.speed, "Rotation", 0.31),
        sceneSlider(.fill, "Zoom", 0.53),
        sceneSlider(.contrast, "Ink Density", 0.63),
    ])
}

public typealias DiveScene = W4bProceduralScene<DiveStyle>
public enum DiveStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "dive", name: "Dive", category: "Generative", params: [
        sceneSlider(.shape, "Bore Shape", 0.49),
        sceneSlider(.complexity, "Nested Ribs", 0.62),
        sceneSlider(.speed, "Descent Rate", 0.43),
        sceneSlider(.density, "Rib Spacing", 0.55),
        sceneSlider(.tilt, "Corkscrew", 0.44),
    ])
}

public typealias GeometryScene = W4bProceduralScene<GeometryStyle>
public enum GeometryStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "geometry", name: "Geometry", category: "Generative", params: [
        sceneSlider(.shape, "Shape Bias", 0.40),
        sceneSlider(.speed, "Ring Rotation", 0.33),
        sceneSlider(.density, "Ring Count", 0.44),
        sceneSlider(.tilt, "Counterrotation", 0.38),
        sceneSlider(.edge, "Stroke Width", 0.38),
    ])
}

public typealias RigScene = W4bProceduralScene<RigStyle>
public enum RigStyle: W4bProceduralStyle {
    public static let descriptor = SceneDescriptor(id: "rig", name: "Rig", category: "Generative", params: [
        sceneSlider(.shape, "Beam Spread", 0.52),
        sceneSlider(.complexity, "LED Pitch", 0.58),
        sceneSlider(.speed, "Pan Rate", 0.44),
        sceneSlider(.density, "Fixtures", 0.72),
        sceneSlider(.fill, "Haze", 0.50),
        sceneSlider(.edge, "Laser Level", 0.45),
    ])
}
