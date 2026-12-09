import OOCore

public struct LookLocks: Equatable, Sendable {
    public enum AssetSlot: Hashable, Sendable {
        case scene(String), layer(String), overlay(Int)
    }

    public var parameters: Set<ParamID>
    public var assets: Set<AssetSlot>

    public init(parameters: Set<ParamID> = [], assets: Set<AssetSlot> = []) {
        self.parameters = parameters
        self.assets = assets
    }

    public func apply(to replacement: Look, preserving current: Look) -> Look {
        var result = replacement
        for id in parameters {
            result.scene.params[id] = current.scene.params[id]
            result.scene.modSlots[id] = current.scene.modSlots[id]
            for index in result.effects.indices {
                let old = current.effects.first { $0.id == result.effects[index].id }
                result.effects[index].params[id] = old?.params[id]
            }
            if let old = current.layer { result.layer?.scene.params[id] = old.scene.params[id] }
            if let old = current.layer { result.layer?.scene.modSlots[id] = old.scene.modSlots[id] }
            for index in result.overlays.indices where current.overlays.indices.contains(index) {
                result.overlays[index].params[id] = current.overlays[index].params[id]
            }
        }
        var restoredOverlays: [(Int, Look.Overlay)] = []
        for asset in assets {
            switch asset {
            case .scene(let key): result.scene.assets[key] = current.scene.assets[key]
            case .layer(let key):
                if result.layer == nil, current.layer?.scene.assets[key] != nil { result.layer = current.layer }
                result.layer?.scene.assets[key] = current.layer?.scene.assets[key]
            case .overlay(let index):
                let old = current.overlays.indices.contains(index) ? current.overlays[index] : nil
                if result.overlays.indices.contains(index) {
                    if let old, old.kind != result.overlays[index].kind {
                        result.overlays[index] = old
                    } else {
                        result.overlays[index].assetID = old?.assetID
                    }
                } else if let old {
                    restoredOverlays.append((index, old))
                }
            }
        }
        result.overlays += restoredOverlays.sorted { $0.0 < $1.0 }.map(\.1)
        return result
    }
}

/// The renderer can crossfade different scenes using both endpoints and the same progress.
public struct LookMorph: Equatable, Sendable {
    public let from: Look
    public let to: Look
    public let startedAt: SignalTime
    public let duration: Double
    private let defaults: [ParamID: Float]

    public init(from: Look, to: Look, startedAt: SignalTime, duration: Double, parameters: [Param] = []) {
        self.from = from
        self.to = to
        self.startedAt = startedAt
        self.duration = duration.isFinite ? min(10, max(0, duration)) : 0
        defaults = Dictionary(parameters.map { ($0.id, $0.default) }, uniquingKeysWith: { _, last in last })
    }

    public func progress(at time: SignalTime) -> Float {
        guard duration > 0 else { return 1 }
        return Float(min(1, max(0, (time.seconds - startedAt.seconds) / duration)))
    }

    public func look(at time: SignalTime) -> Look {
        let progress = progress(at: time)
        if progress == 0 { return from }
        if progress == 1 { return to }
        var result = from
        result.scene.params = blend(from.scene.params, to.scene.params, progress)
        if from.palette.count == to.palette.count {
            result.palette = zip(from.palette, to.palette).map { left, right in
                PaletteColor(red: mix(left.red, right.red, progress), green: mix(left.green, right.green, progress),
                             blue: mix(left.blue, right.blue, progress))
            }
        }
        for index in result.effects.indices {
            if let target = to.effects.first(where: { $0.id == result.effects[index].id }) {
                result.effects[index].params = blend(result.effects[index].params, target.params, progress)
            }
        }
        if var layer = from.layer, let target = to.layer {
            layer.opacity = mix(layer.opacity, target.opacity, progress)
            layer.scene.params = blend(layer.scene.params, target.scene.params, progress)
            result.layer = layer
        }
        for index in result.overlays.indices where to.overlays.indices.contains(index) {
            let target = to.overlays[index]
            if result.overlays[index].kind == target.kind {
                result.overlays[index].params = blend(result.overlays[index].params, target.params, progress)
            }
        }
        return result
    }

    private func blend(_ from: [ParamID: ParamValue], _ to: [ParamID: ParamValue], _ t: Float) -> [ParamID: ParamValue] {
        var result = from
        for id in Set(from.keys).union(to.keys) {
            let fallback = defaults[id].map(ParamValue.scalar)
            if case .scalar(let a) = from[id] ?? fallback, case .scalar(let b) = to[id] ?? fallback {
                result[id] = .scalar(mix(a, b, t))
            }
        }
        return result
    }

    private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a * (1 - t) + b * t }
}
