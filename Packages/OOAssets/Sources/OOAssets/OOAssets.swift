import Foundation
import OOCore

public enum AssetKind: String, Codable, Sendable {
    case image, video, imageSequence, model, font, shader, lut
}

public struct AssetRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: AssetID
    public let kind: AssetKind
    public let name: String
    public let palette: [PaletteColor]

    public init(id: AssetID, kind: AssetKind, name: String, palette: [PaletteColor] = []) {
        self.id = id
        self.kind = kind
        self.name = name
        self.palette = palette
    }
}

public protocol AssetLibrary {
    func asset(id: AssetID) -> AssetRecord?
    func importAsset(at url: URL) async throws -> AssetRecord
}

public protocol ISFParser {
    func parameters(in source: String) throws -> [Param]
}
