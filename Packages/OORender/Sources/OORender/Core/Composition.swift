import Foundation
import Metal
import OOCore

public enum RenderAssignment: Sendable {
    case program, preview, sceneA, sceneB, clean
}

public enum MixSource: Sendable {
    case off
    case manual(Float)
    /// Positive curve values steepen the response near the middle.
    case crossfader(curve: Float = 0, inverted: Bool = false)
    case liveDeck
}

public enum SceneTransition: UInt32, CaseIterable, Sendable {
    case crossfade, cutOnBeat, wipe, lumaDissolve, zoomThrough, glitchCut, iris
}

public struct TransitionSettings: Sendable {
    public var style: SceneTransition
    /// Nil uses 3 seconds across scenes and 1.5 seconds within a scene.
    public var duration: Double?

    public init(_ style: SceneTransition = .crossfade, duration: Double? = nil) {
        self.style = style
        self.duration = duration
    }

    func seconds(sameScene: Bool) -> Double {
        guard let duration, duration.isFinite else { return sameScene ? 1.5 : 3 }
        return min(10, max(0, duration))
    }
}

public enum OverlayPlacement: Sendable {
    case refracted, skipLens, clean
}

/// Text rasterizers, 3D emblem renderers and media providers supply straight-alpha textures,
/// or premultiplied ones (such as `TextOverlayRenderer` output) with `premultiplied` set.
public struct RenderOverlay {
    public var texture: any MTLTexture
    public var placement: OverlayPlacement
    public var center: SIMD2<Float>
    public var size: SIMD2<Float>
    public var angle: Float
    public var opacity: Float
    public var premultiplied: Bool

    public init(texture: any MTLTexture, placement: OverlayPlacement = .clean,
                center: SIMD2<Float> = SIMD2(repeating: 0.5), size: SIMD2<Float> = SIMD2(repeating: 1),
                angle: Float = 0, opacity: Float = 1, premultiplied: Bool = false) {
        self.texture = texture
        self.placement = placement
        self.center = center
        self.size = size
        self.angle = angle
        self.opacity = opacity
        self.premultiplied = premultiplied
    }
}

/// Scene instances belong to one render thread. Pass resolved modulation in the slot's look.
public struct RenderScene {
    public var scene: any VisualScene
    public var look: SceneLook
    public var pixelFormat: MTLPixelFormat
    public var bypassAutoExposure: Bool

    public init(_ scene: any VisualScene, look: SceneLook? = nil,
                pixelFormat: MTLPixelFormat = RenderFormat.scenePixelFormat,
                bypassAutoExposure: Bool = false) {
        self.scene = scene
        self.look = look ?? SceneLook(sceneID: type(of: scene).descriptor.id)
        self.pixelFormat = pixelFormat
        self.bypassAutoExposure = bypassAutoExposure
    }

    func context(from frame: FrameContext, palette: [PaletteColor], particleScale: Float) -> FrameContext {
        var params = frame.params
        params.merge(look.params) { _, slot in slot }
        if let mode = look.mode { params[RenderFormat.sceneMode] = .choice(mode) }
        params[RenderFormat.particleScale] = .scalar(particleScale)
        var assets = frame.assets
        for (slot, id) in look.assets { assets[slot] = frame.assets[id] }
        return FrameContext(signals: frame.signals, params: params, time: frame.time,
                            beat: frame.beat, palette: palette, assets: assets)
    }
}

public struct RenderLook {
    public var a: RenderScene
    public var b: RenderScene?
    public var mix: MixSource
    public var blend: Look.Layer.Blend
    public var layerOpacity: Float
    public var liveDeckTransition: TransitionSettings
    public var palette: [PaletteColor]
    public var overlays: [RenderOverlay]
    public var effects: GlobalEffects

    public init(a: RenderScene, b: RenderScene? = nil, mix: MixSource = .off,
                blend: Look.Layer.Blend = .mix, layerOpacity: Float = 1,
                liveDeckTransition: TransitionSettings = TransitionSettings(),
                palette: [PaletteColor] = [], overlays: [RenderOverlay] = [],
                effects: GlobalEffects = GlobalEffects()) {
        self.a = a
        self.b = b
        self.mix = mix
        self.blend = blend
        self.layerOpacity = layerOpacity
        self.liveDeckTransition = liveDeckTransition
        self.palette = palette
        self.overlays = overlays
        self.effects = effects
    }
}

extension Look.Layer.Blend {
    var shaderIndex: UInt32 {
        switch self {
        case .mix: 0
        case .screen: 1
        case .add: 2
        case .multiply: 3
        case .over: 4
        case .under: 5
        case .mask: 6
        case .lumaKey: 7
        case .difference: 8
        }
    }
}

struct BlendProgress {
    let style: SceneTransition
    let started: SignalTime
    let startBeat: Double
    let duration: Double

    init(_ settings: TransitionSettings, sameScene: Bool, frame: FrameContext) {
        style = settings.style
        started = frame.time
        startBeat = floor(frame.beat)
        duration = settings.seconds(sameScene: sameScene)
    }

    func value(at frame: FrameContext) -> Float {
        if style == .cutOnBeat {
            if floor(frame.beat) > startBeat { return 1 }
            let bpm = frame.signals.tempo?.value.bpm ?? 0
            // The fallback beat advances even if tempo disappears while a Take is armed.
            if !bpm.isFinite || bpm <= 0 {
                return frame.time.seconds - started.seconds >= 0.5 ? 1 : 0
            }
            return 0
        }
        guard duration > 0 else { return 1 }
        return Float(min(1, max(0, (frame.time.seconds - started.seconds) / duration)))
    }
}

struct DeckMix {
    private var settled: Float = 0
    private var from: Float = 0
    private var destination: Float = 0
    private var transition: BlendProgress?
    private var active = false

    mutating func resolve(look: RenderLook, frame: FrameContext) -> (Float, SceneTransition?) {
        let decks = frame.signals.decks?.value
        switch look.mix {
        case .off:
            active = false
            return (0, nil)
        case let .manual(value):
            active = false
            return (finiteClamp(value, 0...1), nil)
        case let .crossfader(curve, inverted):
            active = false
            let x = finiteClamp(decks?.crossfader ?? 0.5, 0...1)
            let power = exp2(finiteClamp(curve, -2...2))
            let shaped = pow(x, power) / (pow(x, power) + pow(1 - x, power))
            return (inverted ? 1 - shaped : shaped, nil)
        case .liveDeck:
            if !active {
                settled = 0
                destination = 0
                transition = nil
                active = true
            }
            if let decks, let deck = decks.liveDeck {
                let next: Float = decks.lookSide(of: deck) == .right ? 1 : 0
                if next != destination {
                    from = settled
                    destination = next
                    transition = BlendProgress(look.liveDeckTransition, sameScene: look.a.look.sceneID == look.b?.look.sceneID, frame: frame)
                }
            }
            guard let transition else { return (settled, nil) }
            let progress = transition.value(at: frame)
            settled = from + (destination - from) * progress
            if progress >= 1 { self.transition = nil }
            return (settled, transition.style)
        }
    }
}

func finiteClamp(_ value: Float, _ range: ClosedRange<Float>, fallback: Float = 0) -> Float {
    guard value.isFinite else { return fallback }
    return min(range.upperBound, max(range.lowerBound, value))
}
