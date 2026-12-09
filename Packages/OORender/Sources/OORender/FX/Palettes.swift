import OOCore

public struct RenderPalette: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let colors: [PaletteColor]

    public init(id: String, name: String, colors: [PaletteColor]) {
        self.id = id
        self.name = name
        self.colors = colors
    }

    private init(_ id: String, _ name: String, _ stops: UInt32...) {
        self.init(id: id, name: name, colors: stops.map {
            PaletteColor(red: Float(($0 >> 16) & 255) / 255, green: Float(($0 >> 8) & 255) / 255,
                         blue: Float($0 & 255) / 255)
        })
    }

    public static let builtIns: [Self] = [
        Self("after-hours", "After Hours", 0x111027, 0x35216b, 0x825ac7, 0xce87f4, 0xf9e3ff),
        Self("amber-arc", "Amber Arc", 0x20130a, 0x733410, 0xdc701b, 0xf8bb57, 0xffefd2),
        Self("blue-hour", "Blue Hour", 0x071725, 0x17365e, 0x3265a7, 0x76b2ea, 0xd5effe),
        Self("brass", "Brass", 0x1b1711, 0x544629, 0x9d7945, 0xdbc177, 0xfff0c1),
        Self("carbon", "Carbon", 0x0d0f10, 0x3b4145, 0x717b80, 0xb0bbc0, 0xf1f4f3),
        Self("citron", "Citron", 0x141e08, 0x395719, 0x729729, 0xc4d843, 0xf2ffb0),
        Self("cold-front", "Cold Front", 0x081c24, 0x114454, 0x1a879e, 0x64cbd5, 0xd7fffa),
        Self("copper", "Copper", 0x23120f, 0x652c23, 0xb64e34, 0xe98f68, 0xffdfc3),
        Self("coral", "Coral", 0x26152c, 0x722b52, 0xc74f71, 0xfa9493, 0xffddd0),
        Self("dawn", "Dawn", 0x241832, 0x554669, 0xa67386, 0xe5aba4, 0xffecd1),
        Self("deep-water", "Deep Water", 0x0a1620, 0x153953, 0x276979, 0x52aa9f, 0xc1f1d8),
        Self("ember", "Ember", 0x211011, 0x6c1b24, 0xc7392b, 0xfc802c, 0xffdd85),
        Self("frost", "Frost", 0x142338, 0x3b5679, 0x7791aa, 0xb7cedd, 0xeaf8ff),
        Self("heather", "Heather", 0x242037, 0x59425d, 0x9b7193, 0xd2a6ba, 0xffe2df),
        Self("jade", "Jade", 0x0b231e, 0x13503f, 0x27916b, 0x72bf94, 0xd2f0c8),
        Self("laser-mint", "Laser Mint", 0x092122, 0x124750, 0x1a9783, 0x57f3a7, 0xd6ffcf),
        Self("lilac", "Lilac", 0x211838, 0x49316f, 0x815caa, 0xb797dc, 0xeeddff),
        Self("magenta", "Magenta", 0x240d24, 0x67164d, 0xb6257d, 0xf56fb4, 0xffd5e8),
        Self("orchard", "Orchard", 0x112627, 0x365446, 0x768354, 0xc7b768, 0xffedaa),
        Self("oxblood", "Oxblood", 0x200d15, 0x571c31, 0x94354a, 0xd67576, 0xffcfbf),
        Self("salt-flat", "Salt Flat", 0x252023, 0x55454a, 0xa18980, 0xd9c0ab, 0xffefd8),
        Self("signal", "Signal", 0x121a33, 0x3b3598, 0x9a429f, 0xef8870, 0xffe78f),
        Self("ultraviolet", "Ultraviolet", 0x150c36, 0x362573, 0x6351d2, 0xa388fb, 0xe8d9ff),
        Self("verdigris", "Verdigris", 0x142324, 0x2a5050, 0x567d77, 0x94b2a2, 0xe1ebce),
    ]
}

extension RenderPalette {
    /// The five colours scenes draw with: an empty look palette falls back to the first built-in palette,
    /// and shorter palettes are spread across five stops, exactly as the frame graph does.
    public static func resolved(_ colors: [PaletteColor]) -> [PaletteColor] { PaletteFade.stops(colors) }
}

struct PaletteFade {
    private var previous: [PaletteColor] = []
    private var destination: [PaletteColor] = []
    private var changedAt = SignalTime(nanoseconds: 0)

    mutating func colors(for requested: [PaletteColor], at time: SignalTime) -> [PaletteColor] {
        if destination.isEmpty {
            destination = Self.stops(requested)
            previous = destination
        } else if requested != destination {
            let next = Self.stops(requested)
            if next != destination {
                previous = colors(at: time)
                destination = next
                changedAt = time
            }
        }
        return colors(at: time)
    }

    private func colors(at time: SignalTime) -> [PaletteColor] {
        let t = Float(min(1, max(0, (time.seconds - changedAt.seconds) / 0.5)))
        guard t < 1, previous != destination else { return destination }
        return zip(previous, destination).map { Self.interpolate($0, $1, t) }
    }

    static func stops(_ colors: [PaletteColor]) -> [PaletteColor] {
        guard !colors.isEmpty else { return RenderPalette.builtIns[0].colors }
        return (0..<5).map { index in
            let p = Float(index) * Float(colors.count - 1) / 4
            let lower = Int(p)
            return interpolate(colors[lower], colors[min(colors.count - 1, lower + 1)], p - Float(lower))
        }
    }

    private static func interpolate(_ a: PaletteColor, _ b: PaletteColor, _ t: Float) -> PaletteColor {
        let start = SIMD3(finiteClamp(a.red, 0...1), finiteClamp(a.green, 0...1), finiteClamp(a.blue, 0...1))
        let end = SIMD3(finiteClamp(b.red, 0...1), finiteClamp(b.green, 0...1), finiteClamp(b.blue, 0...1))
        let color = start + (end - start) * t
        return PaletteColor(red: color.x, green: color.y, blue: color.z)
    }
}
