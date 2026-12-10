import Foundation
import Metal
import OOCore
import OORender

/// Draws one app `Look` through OORender's production frame graph: the real scene,
/// an optional layer scene, the global FX chain, auto-exposure and the flash limiter.
/// Each LookGraph owns its own feedback buffers, so Program, Preview and isolated
/// outputs each get their own instance. Use only from the render queue.
final class LookGraph {
    private let factory: SceneFactory
    private let graph: MetalFrameGraph
    private var primary: (id: String, scene: any VisualScene)?
    private var layer: (id: String, scene: any VisualScene)?
    private var failed: Set<String> = []
    var onProblem: ((String) -> Void)?

    init(device: any MTLDevice, pipelines: RenderPipelines) throws {
        factory = SceneFactory(device: device)
        let black = try factory.make(sceneID: BlackScene.descriptor.id)
        graph = try MetalFrameGraph(pipelines: pipelines, program: RenderLook(a: RenderScene(black)))
        graph.onProblem = { [weak self] in self?.onProblem?($0) }
    }

    var flashLimitMode: FlashLimitMode {
        get { graph.flashLimitMode }
        set { graph.flashLimitMode = newValue }
    }

    /// `.clean` draws the look without its logos and text.
    var assignment: RenderAssignment {
        get { graph.assignment }
        set { graph.assignment = newValue }
    }

    func resize(to size: CGSize, scale: Float) {
        graph.resize(to: size, scale: scale)
    }

    /// `params` are the look's scene params after modulation. `overlays` are its logos and text, drawn
    /// inside the graph so they pass the flash limiter and can sit inside the effects.
    func encode(_ look: Look, params: [ParamID: ParamValue], context: FrameContext, meshes: [AssetID: ObjectMesh] = [:],
                overlays: [RenderOverlay] = [], behindModel: [ObjectScene.Layer] = [],
                into commands: any MTLCommandBuffer, target: any MTLTexture) {
        guard let a = scene(look.scene.sceneID, cached: &primary) else { return }
        // The clean output shows no text, behind the model included.
        let behind = assignment == .clean ? [] : behindModel
        Self.applyModel(look.scene, to: a, meshes: meshes, behind: behind)
        let hasMedia = look.scene.assets[AssetSceneInput.source] != nil
        var sceneLook = look.scene
        sceneLook.params = params
        var render = RenderLook(a: RenderScene(a, look: sceneLook, bypassAutoExposure: hasMedia),
                                palette: look.palette, overlays: overlays, effects: Self.effects(from: params))
        if let layerLook = look.layer, let b = scene(layerLook.scene.sceneID, cached: &layer) {
            Self.applyModel(layerLook.scene, to: b, meshes: meshes,
                            behind: look.scene.sceneID == ObjectScene.descriptor.id ? [] : behind)
            render.b = RenderScene(b, look: layerLook.scene)
            // Manual 0.5 puts the blend at full strength; the layer's opacity scales it.
            render.mix = .manual(0.5)
            render.blend = layerLook.blend
            render.layerOpacity = layerLook.opacity
        } else {
            layer = nil
        }
        graph.program = render
        graph.encode(context: context, into: commands, target: target)
    }

    /// Object scenes show the look's imported model, or their built-in shape while it loads or when none is set.
    private static func applyModel(_ look: SceneLook, to scene: any VisualScene, meshes: [AssetID: ObjectMesh],
                                   behind: [ObjectScene.Layer] = []) {
        guard let object = scene as? ObjectScene else { return }
        try? object.setMesh(look.assets[ShowSession.modelSlot].flatMap { meshes[$0] })
        object.layersBehind = behind
    }

    private func scene(_ id: String, cached: inout (id: String, scene: any VisualScene)?) -> (any VisualScene)? {
        if let cached, cached.id == id { return cached.scene }
        guard !failed.contains(id) else { return cached?.scene }
        do {
            let made = try factory.make(sceneID: id)
            cached = (id, made)
            return made
        } catch {
            failed.insert(id)
            onProblem?("Scene \(id) could not start: \(error)")
            return cached?.scene
        }
    }

    /// Maps the tune panel's macros and FX sliders (0…1 unless noted) onto the FX chain's units.
    static func effects(from params: [ParamID: ParamValue]) -> GlobalEffects {
        func value(_ id: ParamID, _ fallback: Float = 0) -> Float {
            let v = params[id]?.scalar ?? fallback
            return v.isFinite ? v : fallback
        }
        var fx = GlobalEffects()
        fx.symmetry = (value("symmetry") * 12).rounded()
        fx.tiles = 1 + (value("tiles") * 7).rounded()
        fx.twist = value("twist")
        fx.slice = value("slice")
        fx.spin = value("spin")
        fx.lensAmount = value("lens")
        fx.trails = value(.trails, 0.3)
        fx.heat = max(value(.heat, 0.2), value("bloom"))
        fx.kickFlash = value(.heat, 0.2) * 0.5
        fx.fringe = value(.chaos, 0.25) * 0.4
        fx.hueDrift = value("hueDrift")
        fx.vignette = value("vignette")
        fx.brightness = value(.brightness, 1)
        return fx
    }
}

/// A look's overlays for one frame: those the frame graph lays on top, and text drawn inside an Object
/// scene behind its model.
struct LookOverlays {
    var overlays: [RenderOverlay] = []
    var behindModel: [ObjectScene.Layer] = []
}
