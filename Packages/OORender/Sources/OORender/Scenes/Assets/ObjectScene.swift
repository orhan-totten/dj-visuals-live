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
    private let depthState: any MTLDepthStencilState
    private let fallback: ObjectMesh
    private var depth: (any MTLTexture)?
    private var selectedMesh: ObjectMesh?
    private var clock = AssetSceneClock()
    private var uniforms = ObjectUniforms()

    /// Draws only the model over a see-through background, so it can be layered over another scene as an emblem.
    public var transparentBackground = false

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
        fallback = try ObjectMesh.fallback(device: device)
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

        let mesh = selectedMesh ?? fallback
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 0)
        switch uniforms.mode {
        case 2:
            if let pipeline = points[target.pixelFormat] {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(mesh.dust, offset: 0, index: 1)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: mesh.dustCount)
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
    var padding = SIMD2<UInt32>.zero
}
