import Foundation
import Metal
import OOCore
import OOOutput
import OORender

/// Draws each 3D model used as an emblem onto its own see-through square, once per frame,
/// so the emblem compositor can lay it over any scene like a logo. Use only from the render queue.
final class ModelEmblems {
    static let side = 768

    private let factory: SceneFactory
    private let pool: OutputTexturePool
    private var scenes: [AssetID: ObjectScene] = [:]

    init(device: any MTLDevice) {
        factory = SceneFactory(device: device)
        pool = OutputTexturePool(device: device, capacity: 8)
    }

    /// Program and Preview share one render per model; the first look that uses it sets its palette and spin.
    func render(_ looks: [Look], meshes: [AssetID: ObjectMesh], signals: SignalSnapshot, beat: Double,
                at time: SignalTime, into buffer: any MTLCommandBuffer) -> [AssetID: OutputFrame] {
        var frames: [AssetID: OutputFrame] = [:]
        var live = Set<AssetID>()
        for look in looks {
            for overlay in look.overlays where overlay.kind == .emblem {
                guard let id = overlay.assetID, let mesh = meshes[id], !live.contains(id) else { continue }
                live.insert(id)
                guard (overlay.params["opacity"]?.scalar ?? 1) > 0, let scene = scene(for: id),
                      let frame = pool.acquire(width: Self.side, height: Self.side, at: time) else { continue }
                try? scene.setMesh(mesh)
                let params: [ParamID: ParamValue] = [
                    .speed: .scalar(overlay.params[Self.spin]?.scalar ?? Self.defaultSpin),
                    .tilt: .scalar(overlay.params[Self.tilt]?.scalar ?? 0.42),
                    .shape: .scalar(0.75),
                ]
                scene.update(context: FrameContext(signals: signals, params: params, time: time, beat: beat,
                                                   palette: RenderPalette.resolved(look.palette)))
                scene.encode(into: buffer, target: frame.texture)
                frames[id] = frame
            }
        }
        scenes = scenes.filter { live.contains($0.key) }
        return frames
    }

    /// Overlay params a model emblem reads besides position, size and opacity.
    static let spin: ParamID = "spin"
    static let tilt: ParamID = "tilt"
    static let defaultSpin: Float = 0.64

    private func scene(for id: AssetID) -> ObjectScene? {
        if let scene = scenes[id] { return scene }
        guard let scene = try? factory.make(sceneID: ObjectScene.descriptor.id) as? ObjectScene else { return nil }
        scene.transparentBackground = true
        scenes[id] = scene
        return scene
    }
}
