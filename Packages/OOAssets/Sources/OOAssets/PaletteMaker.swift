import Foundation
import OOCore

/// Turns brand colours (hex codes, picks, or an image's colours) into the five-colour palettes scenes use.
public enum PaletteMaker {
    public static let size = 5

    /// Any 1–8 colours become a five-colour scene palette: sorted dark to light, then spread out or blended
    /// so every scene slot has a colour. With `keepOrder` the colours stay in the order given.
    public static func scenePalette(from input: [PaletteColor], keepOrder: Bool = false) -> [PaletteColor] {
        let colors = keepOrder ? input : input.sorted { luminance($0) < luminance($1) }
        guard let first = colors.first else { return [] }
        guard colors.count > 1 else {
            // One colour: a ramp from near-black through it to near-white.
            return [mix(PaletteColor(red: 0.03, green: 0.03, blue: 0.04), first, 0.35), mix(.black, first, 0.75),
                    first, mix(first, .white, 0.45), mix(first, .white, 0.82)]
        }
        if colors.count >= size {
            // Keep the darkest and the lightest, and spread the picks evenly between them.
            return (0..<size).map { colors[Int((Double($0) * Double(colors.count - 1) / Double(size - 1)).rounded())] }
        }
        // Fewer than five: walk the gradient through the given colours, landing on each of them.
        return (0..<size).map { slot in
            let position = Double(slot) * Double(colors.count - 1) / Double(size - 1)
            let low = Int(position.rounded(.down)), high = min(colors.count - 1, low + 1)
            return mix(colors[low], colors[high], Float(position - Double(low)))
        }
    }

    public static func luminance(_ c: PaletteColor) -> Float { 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue }

    public static func mix(_ a: PaletteColor, _ b: PaletteColor, _ t: Float) -> PaletteColor {
        PaletteColor(red: a.red + (b.red - a.red) * t, green: a.green + (b.green - a.green) * t,
                     blue: a.blue + (b.blue - a.blue) * t)
    }

    /// "#E30613", "e30613", "E06" or "0xE30613". Nil when it isn't a colour.
    public static func color(hex: String) -> PaletteColor? {
        var text = hex.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("#") { text.removeFirst() }
        if text.hasPrefix("0x") { text.removeFirst(2) }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return PaletteColor(red: Float((value >> 16) & 255) / 255, green: Float((value >> 8) & 255) / 255,
                            blue: Float(value & 255) / 255)
    }

    public static func hex(_ c: PaletteColor) -> String {
        func byte(_ v: Float) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.red), byte(c.green), byte(c.blue))
    }

    /// Every hex colour in free text, so a pasted line of brand guidelines works.
    public static func colors(inText text: String) -> [PaletteColor] {
        let pattern = try? NSRegularExpression(pattern: "#?(?:0x)?\\b[0-9a-fA-F]{6}\\b|#[0-9a-fA-F]{3}\\b")
        let range = NSRange(text.startIndex..., in: text)
        return (pattern?.matches(in: text, range: range) ?? []).compactMap { match in
            Range(match.range, in: text).flatMap { color(hex: String(text[$0])) }
        }
    }
}

private extension PaletteColor {
    static let black = PaletteColor(red: 0, green: 0, blue: 0)
    static let white = PaletteColor(red: 1, green: 1, blue: 1)
}
