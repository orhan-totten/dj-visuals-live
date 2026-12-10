import Foundation
import Metal
import OOCore

public final class ObjectScene: VisualScene {
    private static let size = sceneParam(.shape, "Scale", 0.68)
    private static let speed = sceneParam(.speed, "Turn Speed", 0.64, max: 4)
    private static let tilt = sceneParam(.tilt, "Tilt", 0.42)
    private static let amount = sceneParam(.density, "Look Amount", 0.7)
    private static let light = sceneParam(.contrast, "Light", 0.75)

    public static let descriptor = SceneDescriptor(
        id: "object", name: "Object", category: "Assets",
        params: [size, speed, tilt, amount, light],
        modes: ["solid", "shatter", "dust", "hologram", "slices", "voxel"]
    )

    private let device: any MTLDevice
    private let backdrop: [MTLPixelFormat: any MTLRenderPipelineState]
    private let surface: [MTLPixelFormat: any MTLRenderPipelineState]
    private let points: [MTLPixelFormat: any MTLRenderPipelineState]
    private let voxels: [MTLPixelFormat: any MTLRenderPipelineState]
    private let behind: [MTLPixelFormat: any MTLRenderPipelineState]
    private let depthState: any MTLDepthStencilState
    private let flatDepth: any MTLDepthStencilState
    private let fallback: ObjectMesh
    private var depth: (any MTLTexture)?
    private var selectedMesh: ObjectMesh?
    private var clock = AssetSceneClock()
    private var uniforms = ObjectUniforms()

    /// Draws only the model over a see-through background, so it can be layered over another scene as an emblem.
    public var transparentBackground = false

    /// Holds the model at a set angle and zoom instead of turning it, for 3D text that must stay readable.
    public struct Pose: Sendable, Equatable {
        /// Turn about the vertical axis and tilt towards the viewer, in radians; 0, 0 faces the camera.
        public var yaw: Float
        public var pitch: Float
        /// Projection scale (what "Scale" sets for a turning model); see `fit(halfExtents:aspect:margin:)`.
        public var zoom: Float
        /// How strongly kicks jolt the model (0 = not at all, 1 = as a model emblem).
        public var kick: Float

        public init(yaw: Float = 0, pitch: Float = 0, zoom: Float = 1, kick: Float = 1) {
            self.yaw = yaw
            self.pitch = pitch
            self.zoom = zoom
            self.kick = kick
        }
    }

    public var pose: Pose?

    /// A see-through picture (premultiplied alpha) drawn over the backdrop and under the model, such as text
    /// that should sit behind the 3D model. `center` and `size` are fractions of the frame, top-left origin.
    public struct Layer {
        public var texture: any MTLTexture
        public var center: SIMD2<Float>
        public var size: SIMD2<Float>
        public var opacity: Float

        public init(texture: any MTLTexture, center: SIMD2<Float> = SIMD2(repeating: 0.5),
                    size: SIMD2<Float> = SIMD2(repeating: 1), opacity: Float = 1) {
            self.texture = texture
            self.center = center
            self.size = size
            self.opacity = opacity
        }
    }

    /// Share of the mesh's dust points the Dust look draws (0.02…1); lower is sparser.
    public var dustFraction: Float = 1

    /// Drawn behind the model, in order. Set before each `encode`.
    public var layersBehind: [Layer] = []

    /// The pose zoom that makes a model with these normalised half-extents fill `margin` of a target
    /// with this width/height aspect, at the camera distance the shader uses.
    public static func fit(halfExtents: SIMD2<Float>, aspect: Float, margin: Float = 0.8) -> Float {
        let cameraDistance: Float = 3.35, baseZoom: Float = 2.04
        let x = halfExtents.x / max(1, aspect), y = halfExtents.y * min(1, aspect)
        return margin * cameraDistance / (baseZoom * max(x, y, 0.001))
    }

    public init(device: any MTLDevice, library: any MTLLibrary) throws {
        self.device = device
        let library = try AssetSceneLibrary.resolve(library, device: device, function: "ooObjectVertex")
        backdrop = try AssetPass.pipelines(device: device, library: library, fragment: "ooObjectBackdrop",
                                          depth: .depth32Float)
        surface = try AssetPass.pipelines(device: device, library: library, vertex: "ooObjectVertex",
                                         fragment: "ooObjectSurface", depth: .depth32Float)
        points = try AssetPass.pipelines(device: device, library: library, vertex: "ooObjectDust",
                                        fragment: "ooObjectPoint", depth: .depth32Float)
        voxels = try AssetPass.pipelines(device: device, library: library, vertex: "ooObjectVoxel",
                                        fragment: "ooObjectSurface", depth: .depth32Float)
        behind = try AssetPass.pipelines(device: device, library: library, vertex: "ooObjectLayerVertex",
                                         fragment: "ooObjectLayerFragment", depth: .depth32Float,
                                         premultipliedBlend: true)
        fallback = try ObjectMesh.fallback(device: device)
        let flat = MTLDepthStencilDescriptor()
        flat.depthCompareFunction = .always
        flat.isDepthWriteEnabled = false
        guard let flatState = device.makeDepthStencilState(descriptor: flat) else { throw AssetSceneError.allocationFailed }
        flatDepth = flatState
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = .less
        descriptor.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: descriptor) else {
            throw AssetSceneError.allocationFailed
        }
        depthState = depth
    }

    /// Apply a prepared mesh between frames. A nil mesh restores the built-in model.
    public func setMesh(_ mesh: ObjectMesh?) throws {
        if let mesh, mesh.vertices.device !== device { throw AssetSceneError.incompatibleDevice }
        selectedMesh = mesh
    }

    /// Resolve outside the display callback. The provider owns the cache and loading policy.
    public func setMesh(id: AssetID, from provider: any ObjectMeshProvider) throws {
        try setMesh(provider.objectMesh(for: id))
    }

    public func resize(to size: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        uniforms.palette = AssetPalette(context.palette)
        uniforms.time = clock.elapsed(at: context.time)
        uniforms.speed = context.assetScalar(Self.speed)
        uniforms.scale = 0.8 + 0.7 * context.assetScalar(Self.size)
        uniforms.tilt = (context.assetScalar(Self.tilt) - 0.5) * 2.2
        uniforms.amount = context.assetScalar(Self.amount)
        uniforms.light = context.assetScalar(Self.light)
        uniforms.kick = AssetSceneClock.kick(in: context)
        uniforms.mode = context.assetMode(in: Self.descriptor)
        if let pose {
            uniforms.yaw = pose.yaw
            uniforms.pitch = pose.pitch
            uniforms.tilt = 0
            uniforms.speed = 0
            uniforms.scale = pose.zoom
            uniforms.kick *= min(1, max(0, pose.kick))
        } else {
            uniforms.yaw = 0.46
            uniforms.pitch = 0.28
        }
    }

    public func encode(into commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        guard let background = backdrop[target.pixelFormat] else { return }
        if depth?.width != target.width || depth?.height != target.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float, width: target.width, height: target.height, mipmapped: false
            )
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            depth = device.makeTexture(descriptor: descriptor)
        }
        guard let depth, let encoder = AssetPass.encoder(commandBuffer, target: target, pipeline: background,
                                                         depth: depth, clear: transparentBackground) else { return }
        uniforms.size = SIMD2(Float(target.width), Float(target.height))
        // The model's fragment shaders read these too, so set them even when the backdrop is skipped.
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 0)
        if !transparentBackground {
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if !layersBehind.isEmpty, let pipeline = behind[target.pixelFormat] {
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(flatDepth)
            for layer in layersBehind where layer.opacity > 0 {
                var values = LayerUniforms(rect: SIMD4(layer.center.x, layer.center.y, layer.size.x, layer.size.y),
                                           opacity: min(1, layer.opacity))
                encoder.setVertexBytes(&values, length: MemoryLayout<LayerUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&values, length: MemoryLayout<LayerUniforms>.stride, index: 0)
                encoder.setFragmentTexture(layer.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 0)
        }

        let mesh = selectedMesh ?? fallback
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 0)
        switch uniforms.mode {
        case 2:
            if let pipeline = points[target.pixelFormat] {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(mesh.dust, offset: 0, index: 1)
                let count = Int((Float(mesh.dustCount) * min(1, max(0.02, dustFraction))).rounded())
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: max(1, count))
            }
        case 5:
            if let pipeline = voxels[target.pixelFormat] {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(mesh.voxels, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36,
                                       instanceCount: mesh.voxelCount)
            }
        default:
            if let pipeline = surface[target.pixelFormat] {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.vertexCount)
            }
        }
        encoder.endEncoding()
    }
}

/// Matches `OOObjectLayer` (32 bytes).
private struct LayerUniforms {
    var rect: SIMD4<Float>
    var opacity: Float
    var padding: (Float, Float, Float) = (0, 0, 0)
}

private struct ObjectUniforms {
    var palette = AssetPalette()
    var size = SIMD2<Float>(1, 1)
    var time: Float = 0
    var speed: Float = 1
    var scale: Float = 1
    var tilt: Float = 0
    var amount: Float = 0.7
    var light: Float = 0.75
    var kick: Float = 0
    var mode: UInt32 = 0
    var yaw: Float = 0.46
    var pitch: Float = 0.28
}
