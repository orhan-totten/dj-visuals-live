import Foundation

public typealias AssetID = String

public struct PaletteColor: Codable, Equatable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float

    public init(red: Float, green: Float, blue: Float) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public struct SceneLook: Codable, Equatable, Sendable {
    public var sceneID: String
    public var mode: String?
    public var params: [ParamID: ParamValue]
    public var modSlots: [ParamID: [ModSlot]]
    public var assets: [String: AssetID]

    public init(sceneID: String, mode: String? = nil, params: [ParamID: ParamValue] = [:],
                modSlots: [ParamID: [ModSlot]] = [:], assets: [String: AssetID] = [:]) {
        self.sceneID = sceneID
        self.mode = mode
        self.params = params
        self.modSlots = modSlots
        self.assets = assets
    }
}

public struct Look: Codable, Equatable, Sendable {
    public struct Effect: Codable, Equatable, Sendable {
        public var id: String
        public var enabled: Bool
        public var params: [ParamID: ParamValue]

        public init(id: String, enabled: Bool = true, params: [ParamID: ParamValue] = [:]) {
            self.id = id
            self.enabled = enabled
            self.params = params
        }
    }

    public struct Layer: Codable, Equatable, Sendable {
        public enum Blend: String, Codable, Sendable {
            case mix, screen, add, multiply, over, under, mask, lumaKey, difference
        }

        public var scene: SceneLook
        public var blend: Blend
        public var opacity: Float

        public init(scene: SceneLook, blend: Blend = .mix, opacity: Float = 1) {
            self.scene = scene
            self.blend = blend
            self.opacity = opacity
        }
    }

    public struct Overlay: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case emblem, text, canvas }

        public var kind: Kind
        public var assetID: AssetID?
        public var text: String?
        public var params: [ParamID: ParamValue]

        public init(kind: Kind, assetID: AssetID? = nil, text: String? = nil,
                    params: [ParamID: ParamValue] = [:]) {
            self.kind = kind
            self.assetID = assetID
            self.text = text
            self.params = params
        }
    }

    public var scene: SceneLook
    public var palette: [PaletteColor]
    public var effects: [Effect]
    public var layer: Layer?
    public var overlays: [Overlay]

    public init(scene: SceneLook, palette: [PaletteColor] = [], effects: [Effect] = [],
                layer: Layer? = nil, overlays: [Overlay] = []) {
        self.scene = scene
        self.palette = palette
        self.effects = effects
        self.layer = layer
        self.overlays = overlays
    }
}

public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchema = 1

    public let schema: Int
    public let id: UUID
    public var name: String
    public var look: Look
    public var tags: [String]
    public var isFavourite: Bool
    public var energyRating: Int?
    public var thumbnailID: AssetID?

    public init(id: UUID = UUID(), name: String, look: Look, tags: [String] = [],
                isFavourite: Bool = false, energyRating: Int? = nil, thumbnailID: AssetID? = nil) {
        self.schema = Self.currentSchema
        self.id = id
        self.name = name
        self.look = look
        self.tags = tags
        self.isFavourite = isFavourite
        self.energyRating = energyRating
        self.thumbnailID = thumbnailID
    }

    private enum CodingKeys: String, CodingKey {
        case schema, id, name, look, tags, isFavourite, energyRating, thumbnailID
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try fields.decode(Int.self, forKey: .schema)
        guard schema == Self.currentSchema else {
            throw DecodingError.dataCorruptedError(
                forKey: .schema, in: fields, debugDescription: "Unsupported preset schema \(schema)"
            )
        }
        self.init(
            id: try fields.decode(UUID.self, forKey: .id),
            name: try fields.decode(String.self, forKey: .name),
            look: try fields.decode(Look.self, forKey: .look),
            tags: try fields.decodeIfPresent([String].self, forKey: .tags) ?? [],
            isFavourite: try fields.decodeIfPresent(Bool.self, forKey: .isFavourite) ?? false,
            energyRating: try fields.decodeIfPresent(Int.self, forKey: .energyRating),
            thumbnailID: try fields.decodeIfPresent(AssetID.self, forKey: .thumbnailID)
        )
    }
}
