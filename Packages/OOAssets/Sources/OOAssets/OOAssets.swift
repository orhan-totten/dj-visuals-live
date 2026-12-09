import Foundation
import OOCore

public enum AssetKind: String, Codable, Sendable {
    case image, video, imageSequence, model, font, shader, lut
}

public enum AssetDropDestination: Sendable {
    case canvas, emblem
}

public enum AssetStorage: String, Codable, Sendable {
    case managed, reference
}

public struct AssetMetadata: Codable, Equatable, Sendable {
    public var width: Int?
    public var height: Int?
    public var duration: Double?
    public var framesPerSecond: Double?
    public var frameCount: Int?
    public var hasAlpha: Bool?
    public var codec: String?

    public init(width: Int? = nil, height: Int? = nil, duration: Double? = nil,
                framesPerSecond: Double? = nil, frameCount: Int? = nil,
                hasAlpha: Bool? = nil, codec: String? = nil) {
        self.width = width
        self.height = height
        self.duration = duration
        self.framesPerSecond = framesPerSecond
        self.frameCount = frameCount
        self.hasAlpha = hasAlpha
        self.codec = codec
    }
}

public struct AssetRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: AssetID
    public let kind: AssetKind
    public let name: String
    public let palette: [PaletteColor]
    public let metadata: AssetMetadata?
    public let mediaPath: String?
    public let thumbnailPath: String?
    public let storage: AssetStorage?
    public var tags: [String]?
    public var isFavourite: Bool?
    public var folder: String?

    public var contentHash: String { id }

    public var dropDestination: AssetDropDestination? {
        switch kind {
        case .image: metadata?.hasAlpha == true ? .emblem : .canvas
        case .video, .imageSequence: .canvas
        default: nil
        }
    }

    public init(id: AssetID, kind: AssetKind, name: String, palette: [PaletteColor] = [],
                metadata: AssetMetadata? = nil, mediaPath: String? = nil,
                thumbnailPath: String? = nil, storage: AssetStorage? = nil,
                tags: [String]? = nil, isFavourite: Bool? = nil, folder: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.palette = palette
        self.metadata = metadata
        self.mediaPath = mediaPath
        self.thumbnailPath = thumbnailPath
        self.storage = storage
        self.tags = tags
        self.isFavourite = isFavourite
        self.folder = folder
    }
}

public protocol AssetLibrary {
    func asset(id: AssetID) -> AssetRecord?
    func importAsset(at url: URL) async throws -> AssetRecord
}

public protocol ISFParser {
    func parameters(in source: String) throws -> [Param]
}

public enum AssetError: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case invalidMedia(String)
    case unsupportedVideoCodec(String)
    case unsupportedSchema(Int)
    case missingAsset(AssetID)
    case changedAsset(AssetID)
    case invalidArchive(String)
    case invalidShader(String)
    case metalUnavailable

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format): "Unsupported asset format: \(format)"
        case .invalidMedia(let detail): "Invalid media: \(detail)"
        case .unsupportedVideoCodec(let codec): "No available video decoder for \(codec). Convert to ProRes or HAP."
        case .unsupportedSchema(let schema): "Unsupported asset schema: \(schema)"
        case .missingAsset(let id): "Asset is missing: \(id)"
        case .changedAsset(let id): "Asset content changed: \(id)"
        case .invalidArchive(let detail): "Invalid On One archive: \(detail)"
        case .invalidShader(let detail): detail
        case .metalUnavailable: "The video texture could not be created on this Metal device."
        }
    }
}
