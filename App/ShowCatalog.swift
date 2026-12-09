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

    /// What each end of a slider does, shown under it so nobody has to guess.
    struct Ends {
        let low: String
        let high: String
        /// Bipolar settings do nothing in the middle and go opposite ways either side.
        var centred = false
    }

    static func ends(for param: Param) -> Ends {
        switch param.id.rawValue {
        case "react": Ends(low: "Calm", high: "Hits hard")
        case "chaos": Ends(low: "Steady", high: "Chaotic")
        case "trails": Ends(low: "No trails", high: "Long trails")
        case "heat": Ends(low: "Cool", high: "Hot")
        case "brightness": Ends(low: "Dim", high: "Bright")
        case "decay": Ends(low: "Snappy", high: "Lingers")
        case "symmetry": Ends(low: "Off", high: "Kaleidoscope")
        case "tiles": Ends(low: "Off", high: "Many tiles")
        case "twist": Ends(low: "← Twist left", high: "Twist right →", centred: true)
        case "slice": Ends(low: "Off", high: "Sliced up")
        case "spin": Ends(low: "↺ Anticlockwise", high: "Clockwise ↻", centred: true)
        case "lens": Ends(low: "Flat", high: "Fisheye")
        case "bloom": Ends(low: "Off", high: "Glowing")
        case "hueDrift": Ends(low: "Fixed colours", high: "Colours cycle")
        case "vignette": Ends(low: "Off", high: "Dark edges")
        case "speed": Ends(low: "Slower", high: "Faster")
        case "density": Ends(low: "Fewer", high: "More")
        case "complexity": Ends(low: "Simpler", high: "More detail")
        case "edge": Ends(low: "Softer", high: "Sharper")
        case "contrast": Ends(low: "Softer", high: "Punchier")
        case "tilt": Ends(low: "Flat", high: "Tilted")
        default: param.min < 0 ? Ends(low: "← Less", high: "More →", centred: true) : Ends(low: "Less", high: "More")
        }
    }

    /// Every production scene from OORender, asset scenes first.
    static let scenes = SceneCatalog.descriptors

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
               look: look(scene: "smoke", palette: 0), tags: ["ambient"], energyRating: 1),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b2")!, name: "Hot Glass",
               look: look(scene: "kaleid", palette: 1), tags: ["warm"], energyRating: 3),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b3")!, name: "Ultraviolet",
               look: look(scene: "geometry", palette: 2), tags: ["build"], energyRating: 4),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b4")!, name: "Afterlight",
               look: look(scene: "canvas", palette: 3), tags: ["sunset"], energyRating: 2),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b5")!, name: "Cold Front",
               look: look(scene: "bulb", palette: 4), tags: ["ambient"], energyRating: 2),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b6")!, name: "Acid Lake",
               look: look(scene: "flow", palette: 5), tags: ["peak"], energyRating: 5),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b7")!, name: "Main Room",
               look: look(scene: "rig", palette: 0), tags: ["peak"], energyRating: 4),
        Preset(id: UUID(uuidString: "21a6be0c-1531-4f02-b7d3-b790839e73b8")!, name: "Deep Dive",
               look: look(scene: "dive", palette: 2), tags: ["build"], energyRating: 3),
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
