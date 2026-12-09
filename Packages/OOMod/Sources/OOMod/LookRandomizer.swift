import OOCore

public struct LookRandomizer: Sendable {
    public enum Kind: Sendable { case shuffle, scene, look }

    public var scenes: [SceneDescriptor]
    public var palettes: [[PaletteColor]]

    public init(scenes: [SceneDescriptor], palettes: [[PaletteColor]]) {
        self.scenes = scenes
        self.palettes = palettes
    }

    public func randomized(_ look: Look, kind: Kind, using random: inout some RandomNumberGenerator) -> Look {
        var result = look
        switch kind {
        case .shuffle:
            if let scene = scenes.filter({ $0.id != look.scene.sceneID }).randomElement(using: &random) {
                let macros = Set(Modulation.macros.map(\.id))
                result.scene = SceneLook(sceneID: scene.id, mode: scene.modes.first,
                                         params: look.scene.params.filter { macros.contains($0.key) },
                                         modSlots: look.scene.modSlots.filter { macros.contains($0.key) })
                for param in scene.params { result.scene.params[param.id] = .scalar(param.default) }
            }
            result.palette = nextPalette(look.palette, using: &random)
        case .scene:
            if let scene = scenes.first(where: { $0.id == look.scene.sceneID }) {
                result.scene.mode = scene.modes.filter { $0 != look.scene.mode }.randomElement(using: &random)
                    ?? look.scene.mode
                roll(scene.params, in: &result, using: &random)
            }
        case .look:
            roll(Modulation.macros, in: &result, using: &random)
            result.palette = nextPalette(look.palette, using: &random)
        }
        return result
    }

    private func roll(_ parameters: [Param], in look: inout Look, using random: inout some RandomNumberGenerator) {
        for param in parameters {
            let position = Float.random(in: 0...1, using: &random)
            look.scene.params[param.id] = .scalar(Modulation.parameterValue(position, for: param))
        }
    }

    private func nextPalette(_ current: [PaletteColor],
                             using random: inout some RandomNumberGenerator) -> [PaletteColor] {
        palettes.filter { $0 != current }.randomElement(using: &random) ?? current
    }
}
