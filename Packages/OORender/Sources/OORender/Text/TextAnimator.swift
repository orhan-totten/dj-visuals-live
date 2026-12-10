import Foundation
import simd

/// How the letters of a text line move. Names and motions are our own.
public enum TextMotion: String, CaseIterable, Codable, Sendable {
    /// Still letters; the whole line pulses with the music.
    case steady
    /// Letters rise into place one after another, then bob on the beat.
    case rise
    /// One more letter appears with each kick.
    case spell
    /// Echo copies above and below spread apart on hits.
    case stack
    /// A swell runs across the letters once per beat.
    case sweep
    /// Letters circle the centre, turning with the tempo.
    case ring
    /// Letters ride a wave that moves with the beat.
    case wave
    /// Letters jump apart on each kick and settle back.
    case jolt

    public var label: String {
        switch self {
        case .steady: "Steady"
        case .rise: "Rise"
        case .spell: "Spell (letter per kick)"
        case .stack: "Stack"
        case .sweep: "Sweep"
        case .ring: "Ring"
        case .wave: "Wave"
        case .jolt: "Jolt"
        }
    }
}

/// How a new line comes in.
public enum TextEntrance: String, CaseIterable, Codable, Sendable {
    case cut, fade, spring, slide

    public var label: String { rawValue.capitalized }
}

public enum TextColouring: String, CaseIterable, Codable, Sendable {
    /// Plain white.
    case white
    /// The palette's brightest colour.
    case palette
    /// Each letter takes the next palette colour.
    case letters
    /// Palette colours flow across the letters with the beat.
    case flow

    public var label: String {
        switch self {
        case .white: "White"
        case .palette: "Palette colour"
        case .letters: "Palette per letter"
        case .flow: "Palette flowing"
        }
    }
}

/// One letter quad to draw. Positions are in frame UV (0…1, y down).
public struct TextGlyphInstance: Equatable, Sendable {
    public var center: SIMD2<Float>
    public var halfSize: SIMD2<Float>
    /// Atlas UV rectangle: origin and size.
    public var atlas: SIMD4<Float>
    public var angle: Float
    /// Straight colour and opacity.
    public var colour: SIMD4<Float>

    public init(center: SIMD2<Float>, halfSize: SIMD2<Float>, atlas: SIMD4<Float>, angle: Float, colour: SIMD4<Float>) {
        self.center = center
        self.halfSize = halfSize
        self.atlas = atlas
        self.angle = angle
        self.colour = colour
    }
}

/// Everything about this frame that moves the letters.
public struct TextMoment: Sendable {
    /// Seconds since this line first showed.
    public var age: Double
    /// Absolute beat position (fractional).
    public var beat: Double
    /// Kicks heard since this line first showed.
    public var kicks: Int
    /// 1 on a kick, falling to 0 over about a beat.
    public var kickPulse: Float
    /// The chosen music level, already scaled by React (0…1).
    public var level: Float

    public init(age: Double, beat: Double, kicks: Int = 0, kickPulse: Float = 0, level: Float = 0) {
        self.age = age
        self.beat = beat
        self.kicks = kicks
        self.kickPulse = kickPulse
        self.level = level
    }
}

/// Where and how a line sits in the frame.
public struct TextPlacement: Sendable {
    public var center: SIMD2<Float>
    /// Letter height as a fraction of the frame height.
    public var size: Float
    /// 1 is the font's own spacing.
    public var spacing: Float
    public var opacity: Float
    public var shadow: Bool
    /// Frame width over height.
    public var aspect: Float

    public init(center: SIMD2<Float> = SIMD2(0.5, 0.5), size: Float = 0.18, spacing: Float = 1, opacity: Float = 1,
                shadow: Bool = false, aspect: Float = 16.0 / 9.0) {
        self.center = center
        self.size = size
        self.spacing = spacing
        self.opacity = opacity
        self.shadow = shadow
        self.aspect = aspect
    }
}

/// Turns a rastered line and this frame's music into letter quads. Pure and allocation-light,
/// so it is safe on the render queue and easy to test.
public enum TextAnimator {
    /// Widest a line may get, as a fraction of the frame width, before it is shrunk to fit.
    public static let maximumWidth: Float = 0.94

    public static func instances(glyphs: [TextRaster.Glyph], rasterWidth: Int, rasterHeight: Int,
                                 motion: TextMotion, entrance: TextEntrance, colouring: TextColouring,
                                 palette: [SIMD3<Float>], placement: TextPlacement,
                                 moment: TextMoment) -> [TextGlyphInstance] {
        guard !glyphs.isEmpty, rasterWidth > 0, rasterHeight > 0 else { return [] }
        let aspect = finite(placement.aspect, 16.0 / 9.0, 0.1...10)
        let spacing = finite(placement.spacing, 1, 0.5...3)
        let W = Float(rasterWidth), H = Float(rasterHeight)
        // Height UV per raster pixel; a pixel is square on screen, so x UV per pixel is that over the aspect.
        var scale = finite(placement.size, 0.18, 0.01...1) / H
        let spread = 1 + (spacing - 1) * Float(glyphs.count - 1) / Float(max(1, glyphs.count))
        let lineWidth = W * spread * scale / aspect
        if motion != .ring, lineWidth > maximumWidth { scale *= maximumWidth / lineWidth }
        let toUV = SIMD2<Float>(scale / aspect, scale)
        let level = finite(moment.level, 0, 0...1)
        let pulse = finite(moment.kickPulse, 0, 0...1)
        let age = Float(max(0, moment.age.isFinite ? moment.age : 0))
        let beat = moment.beat.isFinite ? moment.beat : 0
        let beatPhase = Float(beat - floor(beat))
        let count = glyphs.count
        let opacity = finite(placement.opacity, 1, 0...1)

        // Whole-line entrance.
        var lineAlpha: Float = 1
        var lineScale: Float = 1
        var lineShift = SIMD2<Float>(0, 0)
        switch entrance {
        case .cut: break
        case .fade: lineAlpha = smooth(age / 0.4)
        case .spring: lineScale = spring(age / 0.55)
        case .slide:
            let t = smooth(age / 0.45)
            lineShift.x = (1 - t) * -0.25
            lineAlpha = t
        }
        // The music swells the whole line a little in every motion.
        lineScale *= 1 + 0.16 * level + 0.08 * pulse

        let visible: Int = motion == .spell ? min(count, max(moment.kicks + 1, Int(age / 0.6) + 1)) : count
        var result: [TextGlyphInstance] = []
        result.reserveCapacity(count * (motion == .stack ? 5 : 1) * (placement.shadow ? 2 : 1))

        for glyph in glyphs where glyph.index < visible {
            let i = Float(glyph.index)
            let rest = SIMD2<Float>((glyph.x + glyph.width / 2 - W / 2) * spacing, glyph.y + glyph.height / 2 - H / 2)
            var offset = rest * toUV
            var size = SIMD2<Float>(glyph.width, glyph.height) * toUV / 2
            var angle: Float = 0
            var alpha: Float = 1
            var letterScale: Float = 1

            switch motion {
            case .steady:
                break
            case .rise:
                let t = smooth((age - i * 0.05) / 0.45)
                offset.y += (1 - t) * 0.18
                alpha = t
                offset.y -= sin(Float(beat) * .pi * 2 + i * 0.6) * 0.008 * (0.3 + level)
            case .spell:
                // The newest letter pops in.
                if glyph.index == visible - 1, visible < count || moment.kicks < count {
                    letterScale = 1 + 0.35 * pulse
                }
            case .stack:
                break
            case .sweep:
                let position = beatPhase * Float(count + 2) - 1
                let swell = max(0, 1 - abs(i - position) / 1.6)
                letterScale = 1 + 0.4 * swell * (0.4 + level)
                offset.y -= swell * 0.02
            case .ring:
                // The line's length becomes the circumference; lineWidth is in x UV, so convert to height units.
                let radius = max(0.12, lineWidth * aspect / (2 * .pi)) * (1 + 0.15 * pulse)
                let turn = Float(beat / 8).truncatingRemainder(dividingBy: 1) * 2 * .pi
                let theta = turn + i / Float(count) * 2 * .pi
                offset = SIMD2(sin(theta) * radius / aspect, -cos(theta) * radius)
                angle = theta
            case .wave:
                let phase = Float(beat) * .pi + i * 0.55
                offset.y += sin(phase) * (0.015 + 0.05 * level)
                angle = cos(phase) * 0.12 * (0.3 + level)
            case .jolt:
                let seed = Float(moment.kicks) * 13.17 + i * 7.31
                let jump = pulse * pulse
                offset += SIMD2(hash(seed) - 0.5, hash(seed + 3.1) - 0.5) * SIMD2(0.08 / aspect, 0.08) * jump
                angle = (hash(seed + 5.7) - 0.5) * 0.9 * jump
            }

            offset *= lineScale
            size *= lineScale * letterScale
            let center = placement.center + lineShift + offset
            let atlas = SIMD4(glyph.x / W, glyph.y / H, glyph.width / W, glyph.height / H)
            let rgb = colour(colouring, palette: palette, index: glyph.index, beat: beat)
            let a = alpha * lineAlpha * opacity

            func emit(_ center: SIMD2<Float>, _ rgb: SIMD3<Float>, _ a: Float) {
                guard a > 0.001 else { return }
                if placement.shadow {
                    let drop = SIMD2<Float>(0.006 / aspect, 0.009) * finite(placement.size, 0.18, 0.01...1) / 0.18
                    result.append(TextGlyphInstance(center: center + drop, halfSize: size * 1.04, atlas: atlas,
                                                    angle: angle, colour: SIMD4(0, 0, 0, a * 0.6)))
                }
                result.append(TextGlyphInstance(center: center, halfSize: size, atlas: atlas, angle: angle,
                                                colour: SIMD4(rgb, a)))
            }

            if motion == .stack {
                let gap = finite(placement.size, 0.18, 0.01...1) * (0.55 + 0.45 * pulse + 0.25 * level) * lineScale
                for echo in [2, 1, -1, -2] {
                    let fade = echo.magnitude == 1 ? Float(0.45) : 0.2
                    emit(center + SIMD2(0, Float(echo) * gap), rgb, a * fade)
                }
            }
            emit(center, rgb, a)
        }
        return result
    }

    static func colour(_ mode: TextColouring, palette: [SIMD3<Float>], index: Int, beat: Double) -> SIMD3<Float> {
        guard mode != .white, !palette.isEmpty else { return SIMD3(1, 1, 1) }
        switch mode {
        case .white: return SIMD3(1, 1, 1)
        case .palette:
            return palette.max { luminance($0) < luminance($1) } ?? SIMD3(1, 1, 1)
        case .letters:
            return palette[index % palette.count]
        case .flow:
            let position = Double(index) * 0.35 + beat * 0.25
            let low = Int(floor(position)) % palette.count
            let t = Float(position - floor(position))
            return simd_mix(palette[low], palette[(low + 1) % palette.count], SIMD3(repeating: t))
        }
    }

    private static func luminance(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

    private static func finite(_ value: Float, _ fallback: Float, _ range: ClosedRange<Float>) -> Float {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }

    private static func smooth(_ t: Float) -> Float {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    /// Overshoots then settles: 0.6 → ~1.08 → 1.
    private static func spring(_ t: Float) -> Float {
        let x = min(1, max(0, t))
        guard x < 1 else { return 1 }
        return 1 - 0.4 * exp(-5 * x) * cos(x * 9)
    }

    private static func hash(_ x: Float) -> Float {
        let v = sin(x * 12.9898) * 43758.547
        return v - floor(v)
    }
}
