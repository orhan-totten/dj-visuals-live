import Foundation
import OOControl
import OOCore
import OORender

enum ShowCatalog {
    static let macros = [
        Param(id: .react, name: "React", default: 0.65, min: 0, max: 1),
        Param(id: .chaos, name: "Chaos", default: 0.25, min: 0, max: 1),
        Param(id: .trails, name: "Trails", default: 0.3, min: 0, max: 1),
        Param(id: .heat, name: "Heat", default: 0.2, min: 0, max: 1),
        Param(id: .brightness, name: "Brightness", default: 1, min: 0.6, max: 2.4),
        Param(id: .decay, name: "Decay", default: 0.5, min: 0, max: 1),
    ]

    static let fx = [
        Param(id: "symmetry", name: "Symmetry", default: 0, min: 0, max: 1),
        Param(id: "tiles", name: "Tiles", default: 0, min: 0, max: 1),
        Param(id: "twist", name: "Twist", default: 0, min: -1, max: 1),
        Param(id: "slice", name: "Slice", default: 0, min: 0, max: 1),
        Param(id: "spin", name: "Spin", default: 0, min: -1, max: 1),
        Param(id: "lens", name: "Lens", default: 0, min: 0, max: 1),
        Param(id: "bloom", name: "Bloom", default: 0, min: 0, max: 1),
        Param(id: "hueDrift", name: "Hue drift", default: 0, min: 0, max: 1),
        Param(id: "vignette", name: "Vignette", default: 0, min: 0, max: 1),
    ]

    static let scenes = [
        PulseScene.descriptor,
        SceneDescriptor(id: "canvas", name: "Canvas", category: "Media", params: [
            Param(id: .fill, name: "Media fit", default: 0.5, min: 0, max: 1),
            Param(id: .speed, name: "Speed", default: 0.5, min: 0, max: 1),
        ], modes: ["clean"]),
        SceneDescriptor(id: "solid", name: "Solid", category: "Utility"),
        SceneDescriptor(id: "black", name: "Black", category: "Utility"),
    ]

    struct Palette: Identifiable {
        let name: String
        let colors: [PaletteColor]
        var id: String { name }

        init(_ name: String, _ hex: [UInt32]) {
            self.name = name
            colors = hex.map {
                PaletteColor(red: Float(($0 >> 16) & 255) / 255, green: Float(($0 >> 8) & 255) / 255,
                             blue: Float($0 & 255) / 255)
            }
        }
    }

    static let palettes = [
        Palette("Night Signal", [0x10131F, 0x263960, 0x4670AC, 0x8DBCEE, 0xEDF3FC]),
        Palette("Hot Glass", [0x23141F, 0x56233B, 0xA34559, 0xF18372, 0xFFDBA8]),
        Palette("Ultraviolet", [0x190F32, 0x38286F, 0x624AAA, 0xA789F8, 0xECD7FF]),
        Palette("Afterlight", [0x24191A, 0x693C35, 0xB46842, 0xEAA362, 0xFFE8B5]),
        Palette("Cold Front", [0x0E2125, 0x20434A, 0x4A7683, 0x86B0C5, 0xD0F3EF]),
        Palette("Acid Lake", [0x102717, 0x28503A, 0x65854F, 0xA9C472, 0xE3F6A0]),
    ]

    static let factory: [Preset] = [
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b1")!, name: "Night Signal",
               look: look(scene: PulseScene.descriptor.id, palette: 0), tags: ["ambient"]),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b2")!, name: "Hot Glass",
               look: look(scene: "solid", palette: 1), tags: ["warm"]),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b3")!, name: "Ultraviolet",
               look: look(scene: "solid", palette: 2), tags: ["warm"]),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b4")!, name: "Afterlight",
               look: look(scene: "solid", palette: 3), tags: ["sunset"]),
    ]

    static func look(scene: String, palette: Int) -> Look {
        Look(scene: SceneLook(sceneID: scene, params: Dictionary(uniqueKeysWithValues: macros.map {
            ($0.id, .scalar($0.default))
        })), palette: palettes[palette].colors)
    }

    static var defaultBanks: Banks {
        Banks(slots: Dictionary(uniqueKeysWithValues: factory.enumerated().map { ($0.offset + 1, $0.element.id) }))
    }

    static func label(_ action: Action) -> String {
        switch action {
        case .blackout: "Blackout"
        case .strobe: "Strobe"
        case .flashWhite: "White flash"
        case .logoFlash: "Logo flash"
        case .invert: "Invert"
        case .freezeFrame: "Freeze"
        case .kickBoost: "Kick boost"
        case .drop: "Drop"
        case .nextLook: "Next look"
        case .previousLook: "Prev look"
        case .takePreview: "Take"
        case .tapTempo: "Tap tempo"
        case .downbeatReset: "Downbeat"
        case .panic: "Panic"
        default: String(describing: action)
        }
    }

    static func momentary(_ action: Action) -> Bool {
        switch action {
        case .strobe, .flashWhite, .logoFlash, .kickBoost, .invert: true
        default: false
        }
    }
}
