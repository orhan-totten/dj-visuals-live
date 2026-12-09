import Foundation
import Metal
import OOCore

/// Every built-in scene, in browser order, and a factory that builds them with the right shader library.
public enum SceneCatalog {
    /// Asset scenes come first (SPEC §8.3 A), then generative and utility scenes (§8.3 B and C).
    public static var types: [any VisualScene.Type] {
        let assets: [any VisualScene.Type] = [
            CanvasScene.self, CanvasFilterScene.self, ObjectScene.self, DeckSplitScene.self, ShaderScene.self,
        ]
        return assets + W4bScenes.types.map { $0 as any VisualScene.Type }
    }

    public static var descriptors: [SceneDescriptor] { types.map { $0.descriptor } }

    public static func descriptor(for id: String) -> SceneDescriptor? {
        types.first { $0.descriptor.id == id }?.descriptor
    }

    static func isAssetScene(_ type: any VisualScene.Type) -> Bool {
        type == CanvasScene.self || type == CanvasFilterScene.self || type == ObjectScene.self
            || type == DeckSplitScene.self || type == ShaderScene.self
    }
}

/// Builds scene instances on one device, compiling each shader library once.
/// Not thread-safe: use it from the render thread that owns the scenes.
public final class SceneFactory {
    public let device: any MTLDevice
    private var assetLibrary: (any MTLLibrary)?
    private var generativeLibrary: (any MTLLibrary)?

    public init(device: any MTLDevice) {
        self.device = device
    }

    public func make(sceneID: String) throws -> any VisualScene {
        guard let type = SceneCatalog.types.first(where: { $0.descriptor.id == sceneID }) else {
            throw RenderError.unknownScene(sceneID)
        }
        return try type.init(device: device, library: library(for: type))
    }

    private func library(for type: any VisualScene.Type) throws -> any MTLLibrary {
        if SceneCatalog.isAssetScene(type) {
            if let assetLibrary { return assetLibrary }
            let made = try AssetSceneLibrary.make(device: device)
            assetLibrary = made
            return made
        }
        if let generativeLibrary { return generativeLibrary }
        let made = try W4bScenes.makeLibrary(device: device)
        generativeLibrary = made
        return made
    }
}
