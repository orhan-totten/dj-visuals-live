/// Settings are in display-relative units. Zero amounts bypass their stages.
public struct GlobalEffects: Sendable {
    public enum Lens: UInt32, CaseIterable, Sendable {
        case glassRibs, glassFan, anamorphic, melt, glitch, pixels, flyEye
    }

    public enum StrobeRate: UInt32, CaseIterable, Sendable {
        case quarter = 1, eighth = 2, sixteenth = 4, thirtySecond = 8
    }

    public enum Fade: UInt32, CaseIterable, Sendable {
        case fade, iris, scatter, ink, letterbox, dissolve, focus, pixelResolve
    }

    public var symmetry: Float = 0
    public var tiles: Float = 1
    public var twist: Float = 0
    public var slice: Float = 0
    /// Turns per second.
    public var spin: Float = 0
    public var lens: Lens = .glassRibs
    public var lensAmount: Float = 0
    public var trails: Float = 0
    public var feedbackZoom: Float = 0
    public var feedbackRotation: Float = 0
    public var feedbackHue: Float = 0
    public var heat: Float = 0
    public var kickFlash: Float = 0
    public var fringe: Float = 0
    public var paletteMap: Float = 0
    public var hueDrift: Float = 0
    public var saturation: Float = 1
    public var contrast: Float = 1
    public var invert = false
    public var vignette: Float = 0
    public var strobe: StrobeRate?
    public var strobeAmount: Float = 1
    public var flashWhite: Float = 0
    public var autoExposure = true
    public var brightness: Float = 1
    /// Zero displays the frame and one blacks it out.
    public var blackout: Float = 0
    public var fade: Fade = .fade

    public init() {}
}

extension GlobalEffects {
    func interpolated(to other: Self, progress: Float) -> Self {
        var value = progress < 0.5 ? self : other
        func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * progress }
        value.symmetry = mix(symmetry, other.symmetry)
        value.tiles = mix(tiles, other.tiles)
        value.twist = mix(twist, other.twist)
        value.slice = mix(slice, other.slice)
        value.spin = mix(spin, other.spin)
        value.lensAmount = mix(lensAmount, other.lensAmount)
        value.trails = mix(trails, other.trails)
        value.feedbackZoom = mix(feedbackZoom, other.feedbackZoom)
        value.feedbackRotation = mix(feedbackRotation, other.feedbackRotation)
        value.feedbackHue = mix(feedbackHue, other.feedbackHue)
        value.heat = mix(heat, other.heat)
        value.kickFlash = mix(kickFlash, other.kickFlash)
        value.fringe = mix(fringe, other.fringe)
        value.paletteMap = mix(paletteMap, other.paletteMap)
        value.hueDrift = mix(hueDrift, other.hueDrift)
        value.saturation = mix(saturation, other.saturation)
        value.contrast = mix(contrast, other.contrast)
        value.vignette = mix(vignette, other.vignette)
        value.strobeAmount = mix(strobeAmount, other.strobeAmount)
        value.flashWhite = mix(flashWhite, other.flashWhite)
        value.brightness = mix(brightness, other.brightness)
        value.blackout = mix(blackout, other.blackout)
        return value
    }
}
