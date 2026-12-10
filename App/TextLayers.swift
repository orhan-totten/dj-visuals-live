import Foundation
import Metal
import OOCore
import OOOutput
import OORender
import os

/// The overlay params a text layer reads. Choices are stored as `.choice`, switches as `.toggle`.
enum TextKeys {
    static let line: ParamID = "line"
    static let x: ParamID = "x"
    static let y: ParamID = "y"
    static let size: ParamID = "size"
    static let opacity: ParamID = "opacity"
    static let spacing: ParamID = "spacing"
    static let font: ParamID = "font"
    static let motion: ParamID = "motion"
    static let entrance: ParamID = "entrance"
    static let colour: ParamID = "colour"
    static let placement: ParamID = "placement"
    static let outline: ParamID = "outline"
    static let shadow: ParamID = "shadow"
    static let react: ParamID = "react"
    static let reactTo: ParamID = "reactTo"
    /// "flat" or "3d".
    static let dimension: ParamID = "dimension"
    /// 3D extrusion, as a fraction of the letter size.
    static let thickness: ParamID = "thickness"
    /// How 3D text turns: one of `Turn`.
    static let turn: ParamID = "turn"
    /// The Object scene style 3D text is drawn in (solid, shatter, dust, hologram, slices, voxel).
    static let look3D: ParamID = "look3D"
    /// "front" or "behind" logos, 3D model emblems and the Object scene's model.
    static let stack: ParamID = "stack"
    static let defaultThickness: Float = 0.35
    /// Dust look only: how many points draw the letters, and how far they drift from them.
    static let dustDensity: ParamID = "dustDensity"
    static let dustSpread: ParamID = "dustSpread"
    static let defaultDustDensity: Float = 0.5
    static let defaultDustSpread: Float = 0.35
    /// Points a 3D text line can draw in the Dust look at full density.
    static let dustSamples = 60_000

    static let defaultSize: Float = 0.16
    static let defaultReact: Float = 0.6
    static let maximumLayers = 4

    /// Fields typed in braces that fill in live, with their meaning for the UI.
    static let fields: [(token: String, meaning: String)] = [
        ("{artist}", "artist of the live track"), ("{title}", "title of the live track"),
        ("{track}", "Artist – Title"), ("{bpm}", "tempo"), ("{time}", "clock, 23:45"),
    ]

    /// Where a text layer sits in the picture.
    enum Placement: String, CaseIterable {
        case clean, skipLens, refracted

        var label: String {
            switch self {
            case .clean: "On top"
            case .skipLens: "Under trails and colour"
            case .refracted: "Inside the visuals"
            }
        }

        var help: String {
            switch self {
            case .clean: "Sharp and readable, above every effect"
            case .skipLens: "Picks up trails, colour and glow but not the mirror and lens effects"
            case .refracted: "Mirrored, twisted and smeared with the rest of the picture"
            }
        }

        var overlay: OORender.OverlayPlacement {
            switch self {
            case .clean: .clean
            case .skipLens: .skipLens
            case .refracted: .refracted
            }
        }
    }

    enum Source: String, CaseIterable {
        case kick, bass, vocal, hats, energy

        var label: String {
            switch self {
            case .kick: "Kick"
            case .bass: "Bass"
            case .vocal: "Vocal"
            case .hats: "Hats"
            case .energy: "Energy"
            }
        }

        func level(_ audio: AudioFeatures) -> Float {
            switch self {
            case .kick: audio.kick
            case .bass: audio.bass
            case .vocal: audio.vocal
            case .hats: audio.hatsAir
            case .energy: audio.energy
            }
        }
    }

    enum Turn: String, CaseIterable {
        case still, sway, swing, spin
        var label: String {
            switch self {
            case .still: "Facing"
            case .sway: "Sway"
            case .swing: "Swing on the beat"
            case .spin: "Spin"
            }
        }
    }

    static func is3D(_ overlay: Look.Overlay) -> Bool { choice(overlay, dimension) == "3d" }
    static func isBehind(_ overlay: Look.Overlay) -> Bool { choice(overlay, stack) == "behind" }

    static func lines(_ text: String?) -> [String] {
        (text ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The line a layer shows now, with live fields filled in.
    static func currentLine(_ overlay: Look.Overlay, fields: [String: String]) -> String? {
        let lines = lines(overlay.text)
        guard !lines.isEmpty else { return nil }
        let index = Int(overlay.params[line]?.scalar ?? 0)
        var shown = lines[((index % lines.count) + lines.count) % lines.count]
        guard shown.contains("{") else { return shown }
        for (key, value) in fields { shown = shown.replacingOccurrences(of: "{\(key)}", with: value) }
        return shown
    }

    static func choice(_ overlay: Look.Overlay, _ key: ParamID) -> String? {
        if case .choice(let value) = overlay.params[key] { return value }
        return nil
    }

    static func toggle(_ overlay: Look.Overlay, _ key: ParamID) -> Bool {
        if case .toggle(let value) = overlay.params[key] { return value }
        return false
    }

    static func style(_ overlay: Look.Overlay) -> TextStyle {
        TextStyle(fontName: choice(overlay, font) ?? TextStyle.defaultFont, outline: toggle(overlay, outline))
    }
}

/// One drawn text layer: an overlay for the frame graph, and whether it goes behind models and logos.
struct TextOverlay {
    var overlay: RenderOverlay
    var behind: Bool
}

/// Draws a look's text layers into see-through overlays for the frame graph. Lines are rastered on a
/// background queue; until a new line is ready the previous one keeps showing. Use only from the render queue.
final class TextLayers {
    private struct Key: Hashable {
        let line: String
        let style: TextStyle
    }

    private final class Atlas: @unchecked Sendable {
        let glyphs: [TextRaster.Glyph]
        let width: Int
        let height: Int
        let texture: any MTLTexture
        var lastUsed: Double = 0

        init(raster: TextRaster, texture: any MTLTexture) {
            glyphs = raster.glyphs
            width = raster.width
            height = raster.height
            self.texture = texture
        }
    }

    /// A built 3D line: the GPU mesh plus how to frame it.
    private final class Solid: @unchecked Sendable {
        let mesh: ObjectMesh
        let halfExtents: SIMD2<Float>
        var lastUsed: Double = 0

        init(mesh: ObjectMesh, halfExtents: SIMD2<Float>) {
            self.mesh = mesh
            self.halfExtents = halfExtents
        }
    }

    private struct SolidKey: Hashable {
        let line: String
        let font: String
        let thickness: Float
    }

    private struct LineState {
        var key: Key
        var shownAt: SignalTime
        var kicks = 0
        var lastKick: SignalTime?
        var level: Float = 0
        var atlas: Atlas?
        var touched = true
    }

    private struct Inbox {
        var ready: [Key: Atlas] = [:]
        var pending: Set<Key> = []
        var solids: [SolidKey: Solid] = [:]
        var pendingSolids: Set<SolidKey> = []
        /// Lines with nothing to extrude (emoji, symbols the font lacks): not retried every frame.
        var failedSolids: Set<SolidKey> = []
    }

    private struct SolidState {
        var key: SolidKey
        var solid: Solid?
        var shownAt: SignalTime
        var touched = true
    }

    private let device: any MTLDevice
    private let renderer: TextOverlayRenderer
    private let pool: OutputTexturePool
    private let builder = DispatchQueue(label: "com.onone.visuals.text", qos: .userInitiated)
    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
    private var cache: [Key: Atlas] = [:]
    private var states: [String: LineState] = [:]
    private var solids: [SolidKey: Solid] = [:]
    private var solidStates: [String: SolidState] = [:]
    private var scenes: [String: ObjectScene] = [:]
    private let factory: SceneFactory

    init?(device: any MTLDevice) {
        guard let renderer = try? TextOverlayRenderer(device: device) else { return nil }
        self.device = device
        self.renderer = renderer
        factory = SceneFactory(device: device)
        // Program and Preview with up to four layers each, plus frames still on the GPU.
        pool = OutputTexturePool(device: device, capacity: TextKeys.maximumLayers * 4 + 6)
    }

    /// Call once per frame before `overlays`.
    func beginFrame(at now: SignalTime) {
        let (arrived, built) = inbox.withLock { inbox -> ([Key: Atlas], [SolidKey: Solid]) in
            defer {
                inbox.ready.removeAll()
                inbox.solids.removeAll()
            }
            return (inbox.ready, inbox.solids)
        }
        cache.merge(arrived) { _, new in new }
        solids.merge(built) { _, new in new }
        for key in states.keys { states[key]?.touched = false }
        for key in solidStates.keys { solidStates[key]?.touched = false }
        if solids.count > 24 {
            let cutoff = now.seconds - 20
            solids = solids.filter { $0.value.lastUsed > cutoff }
        }
        if cache.count > 48 {
            let cutoff = now.seconds - 20
            cache = cache.filter { $0.value.lastUsed > cutoff }
        }
    }

    /// Call once per frame after every `overlays` call: forgets layers no look showed this frame.
    func endFrame() {
        states = states.filter(\.value.touched)
        solidStates = solidStates.filter(\.value.touched)
        scenes = scenes.filter { solidStates[$0.key] != nil }
    }

    /// `role` keeps Program and Preview animations apart. `size` is the graph's internal size.
    func overlays(for look: Look, role: String, size: CGSize, fields: [String: String], signals: SignalSnapshot,
                  events: [SignalSample<SignalEvent>], beat: Double, at now: SignalTime,
                  into buffer: any MTLCommandBuffer, leases: inout [OutputFrame]) -> [TextOverlay] {
        guard look.overlays.contains(where: { $0.kind == .text }) else { return [] }
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0 else { return [] }
        let palette = RenderPalette.resolved(look.palette).map { SIMD3($0.red, $0.green, $0.blue) }
        let kicked = events.last { $0.value.kind == .kick }
        let kickCount = events.filter { $0.value.kind == .kick }.count
        let audio = signals.audio?.value ?? AudioFeatures()
        var result: [TextOverlay] = []
        var drawn = 0
        for (index, overlay) in look.overlays.enumerated() where overlay.kind == .text {
            guard drawn < TextKeys.maximumLayers else { break }
            drawn += 1
            let opacity = overlay.params[TextKeys.opacity]?.scalar ?? 1
            guard opacity > 0, let line = TextKeys.currentLine(overlay, fields: fields) else { continue }
            let id = "\(role)#\(index)"
            if TextKeys.is3D(overlay) {
                if let solid = solidOverlay(overlay, line: line, id: id, look: look, size: size, signals: signals,
                                            beat: beat, at: now, into: buffer, leases: &leases) {
                    result.append(TextOverlay(overlay: solid, behind: TextKeys.isBehind(overlay)))
                }
                continue
            }
            let key = Key(line: line, style: TextKeys.style(overlay))
            var state = states[id] ?? LineState(key: key, shownAt: now)
            if state.key != key {
                // A new line (or font) restarts the entrance once its atlas is ready.
                if atlas(for: key, at: now) != nil {
                    state = LineState(key: key, shownAt: now, atlas: atlas(for: key, at: now))
                }
            } else if state.atlas == nil {
                state.atlas = atlas(for: key, at: now)
                if state.atlas != nil { state.shownAt = now }
            }
            state.touched = true
            if let kicked {
                state.kicks += kickCount
                state.lastKick = kicked.timestamp
            }
            let react = min(1, max(0, overlay.params[TextKeys.react]?.scalar ?? TextKeys.defaultReact))
            let source = TextKeys.Source(rawValue: TextKeys.choice(overlay, TextKeys.reactTo) ?? "") ?? .kick
            let raw = min(1, max(0, source.level(audio)))
            // Fast attack, gentle release, so text breathes rather than flickers.
            state.level += (raw - state.level) * (raw > state.level ? 0.6 : 0.12)
            states[id] = state
            guard let atlas = state.atlas, let target = pool.acquire(width: width, height: height, at: now) else {
                continue
            }
            let sinceKick = state.lastKick.map { Float(now.seconds - $0.seconds) } ?? 10
            let pulse = max(0, 1 - sinceKick / 0.4)
            let moment = TextMoment(age: now.seconds - state.shownAt.seconds, beat: beat, kicks: state.kicks,
                                    kickPulse: pulse * pulse * react, level: state.level * react)
            let placement = TextPlacement(
                center: SIMD2(overlay.params[TextKeys.x]?.scalar ?? 0.5, overlay.params[TextKeys.y]?.scalar ?? 0.5),
                size: overlay.params[TextKeys.size]?.scalar ?? TextKeys.defaultSize,
                spacing: overlay.params[TextKeys.spacing]?.scalar ?? 1, opacity: opacity,
                shadow: TextKeys.toggle(overlay, TextKeys.shadow), aspect: Float(width) / Float(height))
            let glyphs = TextAnimator.instances(
                glyphs: atlas.glyphs, rasterWidth: atlas.width, rasterHeight: atlas.height,
                motion: TextMotion(rawValue: TextKeys.choice(overlay, TextKeys.motion) ?? "") ?? .steady,
                entrance: TextEntrance(rawValue: TextKeys.choice(overlay, TextKeys.entrance) ?? "") ?? .fade,
                colouring: TextColouring(rawValue: TextKeys.choice(overlay, TextKeys.colour) ?? "") ?? .white,
                palette: palette, placement: placement, moment: moment)
            renderer.encode([(atlas.texture, glyphs)], into: buffer, target: target.texture)
            leases.append(target)
            let where_ = TextKeys.Placement(rawValue: TextKeys.choice(overlay, TextKeys.placement) ?? "") ?? .clean
            result.append(TextOverlay(overlay: RenderOverlay(texture: target.texture, placement: where_.overlay,
                                                             premultiplied: true),
                                      behind: TextKeys.isBehind(overlay)))
        }
        return result
    }

    /// 3D text: the line extruded from the font's outlines, lit and moved by the Object scene, in its own box.
    private func solidOverlay(_ overlay: Look.Overlay, line: String, id: String, look: Look, size: CGSize,
                              signals: SignalSnapshot, beat: Double, at now: SignalTime,
                              into buffer: any MTLCommandBuffer, leases: inout [OutputFrame]) -> RenderOverlay? {
        let thickness = min(1, max(0.05, overlay.params[TextKeys.thickness]?.scalar ?? TextKeys.defaultThickness))
        let key = SolidKey(line: line, font: TextKeys.style(overlay).fontName,
                           thickness: (thickness * 20).rounded() / 20)
        var state = solidStates[id] ?? SolidState(key: key, solid: nil, shownAt: now)
        if state.key != key {
            if let ready = solid(for: key, at: now) { state = SolidState(key: key, solid: ready, shownAt: now) }
        } else if state.solid == nil, let ready = solid(for: key, at: now) {
            state.solid = ready
            state.shownAt = now
        }
        state.touched = true
        solidStates[id] = state
        guard let solid = state.solid else { return nil }
        solid.lastUsed = now.seconds

        let scene: ObjectScene
        if let existing = scenes[id] {
            scene = existing
        } else {
            guard let made = try? factory.make(sceneID: ObjectScene.descriptor.id) as? ObjectScene else { return nil }
            made.transparentBackground = true
            scenes[id] = made
            scene = made
        }
        try? scene.setMesh(solid.mesh)

        // The box follows the word's shape, in steps so the texture pool can reuse its textures.
        let ratio = solid.halfExtents.x / max(solid.halfExtents.y, 0.01)
        let aspect = min(6, max(1, (ratio * 2).rounded() / 2))
        let width = min(2048, Int(560 * aspect) / 16 * 16)
        let height = max(16, Int(Float(width) / aspect) / 16 * 16)
        guard let target = pool.acquire(width: width, height: height, at: now) else { return nil }

        let age = Float(now.seconds - state.shownAt.seconds)
        let phase = Float(beat) * .pi
        let turn = TextKeys.Turn(rawValue: TextKeys.choice(overlay, TextKeys.turn) ?? "") ?? .sway
        var yaw: Float = 0, pitch: Float = 0
        switch turn {
        case .still: break
        case .sway:
            yaw = 0.32 * sin(phase / 4)
            pitch = 0.1 * sin(phase / 8)
        case .swing:
            yaw = 0.55 * sin(phase / 2)
            pitch = 0.08 * sin(phase / 4)
        case .spin:
            yaw = age * 1.1
        }
        let margin: Float = 0.8
        let react = min(1, max(0, overlay.params[TextKeys.react]?.scalar ?? TextKeys.defaultReact))
        scene.pose = .init(yaw: yaw, pitch: pitch,
                           zoom: ObjectScene.fit(halfExtents: solid.halfExtents, aspect: aspect, margin: margin),
                           kick: react * 0.6)
        let mode = TextKeys.choice(overlay, TextKeys.look3D) ?? ObjectScene.descriptor.modes[0]
        // In Dust, "Look Amount" is how far the points drift; the density slider picks how many draw.
        let dust = mode == "dust"
        let spread = dust ? min(1, max(0, overlay.params[TextKeys.dustSpread]?.scalar ?? TextKeys.defaultDustSpread)) : 0.7
        let density = min(1, max(0.02, overlay.params[TextKeys.dustDensity]?.scalar ?? TextKeys.defaultDustDensity))
        scene.dustFraction = density
        scene.update(context: FrameContext(signals: signals,
                                           params: [AssetSceneInput.mode: .choice(mode), .density: .scalar(spread),
                                                    .contrast: .scalar(0.8)],
                                           time: now, beat: beat, palette: RenderPalette.resolved(look.palette)))
        scene.encode(into: buffer, target: target.texture)
        leases.append(target)

        // Frame it: the letters' height on screen matches the Size setting, as flat text does.
        let frameAspect = Float(size.width / max(1, size.height))
        let fitted = ObjectScene.fit(halfExtents: solid.halfExtents, aspect: aspect, margin: margin)
        let letters = solid.halfExtents.y * fitted * 2.04 / 3.35
        let textSize = overlay.params[TextKeys.size]?.scalar ?? TextKeys.defaultSize
        var boxHeight = textSize * 1.4 / max(letters, 0.05)
        var boxWidth = boxHeight * aspect / frameAspect
        if boxWidth > 0.98 {
            boxHeight *= 0.98 / boxWidth
            boxWidth = 0.98
        }
        var center = SIMD2(overlay.params[TextKeys.x]?.scalar ?? 0.5, overlay.params[TextKeys.y]?.scalar ?? 0.5)
        var opacity = overlay.params[TextKeys.opacity]?.scalar ?? 1
        var grow: Float = 1
        switch TextEntrance(rawValue: TextKeys.choice(overlay, TextKeys.entrance) ?? "") ?? .fade {
        case .cut: break
        case .fade: opacity *= min(1, age / 0.5)
        case .spring: grow = age >= 1.2 ? 1 : 1 - exp(-6 * age) * cos(11 * age)
        case .slide:
            let t = min(1, age / 0.6)
            center.x -= (1 - t) * (1 - t) * 0.35
            opacity *= t
        }
        let placement = TextKeys.Placement(rawValue: TextKeys.choice(overlay, TextKeys.placement) ?? "") ?? .clean
        return RenderOverlay(texture: target.texture, placement: placement.overlay, center: center,
                             size: SIMD2(boxWidth, boxHeight) * max(0.01, grow), opacity: opacity, premultiplied: true)
    }

    /// The 3D mesh for a line if it is built; otherwise starts building it and returns nil.
    private func solid(for key: SolidKey, at now: SignalTime) -> Solid? {
        if let solid = solids[key] {
            solid.lastUsed = now.seconds
            return solid
        }
        let start = inbox.withLock { inbox -> Bool in
            if inbox.solids[key] != nil || inbox.pendingSolids.contains(key) || inbox.failedSolids.contains(key) {
                return false
            }
            inbox.pendingSolids.insert(key)
            return true
        }
        guard start else { return nil }
        let device = SendableMetalDevice(device)
        builder.async { @Sendable [inbox] in
            let built: Solid? = TextMesh.make(line: key.line, fontName: key.font, thickness: key.thickness)
                .flatMap { text in
                    (try? ObjectMesh(device: device.device, positions: text.positions, indices: text.indices,
                                     normals: text.normals, dustSamples: TextKeys.dustSamples)).map { Solid(mesh: $0, halfExtents: text.normalizedHalfExtents) }
                }
            inbox.withLock { inbox in
                inbox.pendingSolids.remove(key)
                if let built { inbox.solids[key] = built } else { inbox.failedSolids.insert(key) }
            }
        }
        return nil
    }

    /// The atlas for a line if it is built; otherwise starts building it and returns nil.
    private func atlas(for key: Key, at now: SignalTime) -> Atlas? {
        if let atlas = cache[key] {
            atlas.lastUsed = now.seconds
            return atlas
        }
        let start = inbox.withLock { inbox -> Bool in
            if inbox.ready[key] != nil || inbox.pending.contains(key) { return false }
            inbox.pending.insert(key)
            return true
        }
        guard start else { return nil }
        let device = SendableMetalDevice(device)
        builder.async { @Sendable [inbox] in
            let raster = TextRaster.make(line: key.line, style: key.style)
            let texture = raster.texture(device: device.device)
            inbox.withLock { inbox in
                inbox.pending.remove(key)
                if let texture { inbox.ready[key] = Atlas(raster: raster, texture: texture) }
            }
        }
        return nil
    }
}

/// MTLDevice is thread-safe; this lets one cross onto the text builder queue.
private struct SendableMetalDevice: @unchecked Sendable {
    let device: any MTLDevice
    init(_ device: any MTLDevice) { self.device = device }
}
