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
    }

    private let device: any MTLDevice
    private let renderer: TextOverlayRenderer
    private let pool: OutputTexturePool
    private let builder = DispatchQueue(label: "com.onone.visuals.text", qos: .userInitiated)
    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
    private var cache: [Key: Atlas] = [:]
    private var states: [String: LineState] = [:]

    init?(device: any MTLDevice) {
        guard let renderer = try? TextOverlayRenderer(device: device) else { return nil }
        self.device = device
        self.renderer = renderer
        // Program and Preview with up to four layers each, plus frames still on the GPU.
        pool = OutputTexturePool(device: device, capacity: TextKeys.maximumLayers * 2 + 4)
    }

    /// Call once per frame before `overlays`.
    func beginFrame(at now: SignalTime) {
        let arrived = inbox.withLock { inbox -> [Key: Atlas] in
            defer { inbox.ready.removeAll() }
            return inbox.ready
        }
        cache.merge(arrived) { _, new in new }
        for key in states.keys { states[key]?.touched = false }
        if cache.count > 48 {
            let cutoff = now.seconds - 20
            cache = cache.filter { $0.value.lastUsed > cutoff }
        }
    }

    /// Call once per frame after every `overlays` call: forgets layers no look showed this frame.
    func endFrame() {
        states = states.filter(\.value.touched)
    }

    /// `role` keeps Program and Preview animations apart. `size` is the graph's internal size.
    func overlays(for look: Look, role: String, size: CGSize, fields: [String: String], signals: SignalSnapshot,
                  events: [SignalSample<SignalEvent>], beat: Double, at now: SignalTime,
                  into buffer: any MTLCommandBuffer, leases: inout [OutputFrame]) -> [RenderOverlay] {
        guard look.overlays.contains(where: { $0.kind == .text }) else { return [] }
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0 else { return [] }
        let palette = RenderPalette.resolved(look.palette).map { SIMD3($0.red, $0.green, $0.blue) }
        let kicked = events.last { $0.value.kind == .kick }
        let kickCount = events.filter { $0.value.kind == .kick }.count
        let audio = signals.audio?.value ?? AudioFeatures()
        var result: [RenderOverlay] = []
        var drawn = 0
        for (index, overlay) in look.overlays.enumerated() where overlay.kind == .text {
            guard drawn < TextKeys.maximumLayers else { break }
            drawn += 1
            let opacity = overlay.params[TextKeys.opacity]?.scalar ?? 1
            guard opacity > 0, let line = TextKeys.currentLine(overlay, fields: fields) else { continue }
            let key = Key(line: line, style: TextKeys.style(overlay))
            let id = "\(role)#\(index)"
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
            result.append(RenderOverlay(texture: target.texture, placement: where_.overlay, premultiplied: true))
        }
        return result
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
