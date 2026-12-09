import Foundation
import OOCore
import OOSerato

public struct TrackRule: Codable, Equatable, Identifiable, Sendable {
    public enum Field: String, Codable, Sendable {
        case title, artist, album, genre, bpm, key, comment, grouping, file, deck, startedAt, crate, playlist
    }

    public enum Condition: Codable, Equatable, Sendable {
        case equals(Field, String)
        case contains(Field, String)
        case bpmRange(min: Double, max: Double)
    }

    public enum Result: Codable, Equatable, Sendable {
        case loadPreset(UUID), loadTaggedPreset(String), setPool(PresetPool), setCanvasSource(AssetID)
    }

    public let id: UUID
    public var enabled: Bool
    public var conditions: [Condition]
    public var results: [Result]

    public init(id: UUID = UUID(), enabled: Bool = true, conditions: [Condition], results: [Result]) {
        self.id = id
        self.enabled = enabled
        self.conditions = conditions
        self.results = results
    }

    func matches(_ track: SeratoTrack, crate: String?, playlist: String?) -> Bool {
        enabled && !conditions.isEmpty && conditions.allSatisfy { condition in
            switch condition {
            case .equals(let field, let expected):
                guard !expected.isEmpty, let value = Self.value(field, track: track, crate: crate, playlist: playlist)
                else { return false }
                return value.caseInsensitiveCompare(expected) == .orderedSame
            case .contains(let field, let part):
                guard !part.isEmpty, let value = Self.value(field, track: track, crate: crate, playlist: playlist)
                else { return false }
                return value.range(of: part, options: .caseInsensitive) != nil
            case .bpmRange(let min, let max):
                guard let bpm = track.bpm else { return false }
                return bpm >= min && bpm <= max
            }
        }
    }

    private static func value(_ field: Field, track: SeratoTrack, crate: String?, playlist: String?) -> String? {
        switch field {
        case .title: return track.title
        case .artist: return track.artist
        case .album: return track.album
        case .genre: return track.genre
        case .bpm: return track.bpm.map { String($0) }
        case .key: return track.key
        case .comment: return track.comment
        case .grouping: return track.grouping
        case .file: return track.file?.path
        case .deck: return track.deck.map { $0 == .a ? "A" : "B" }
        case .startedAt: return track.startedAt?.ISO8601Format()
        case .crate: return crate
        case .playlist: return playlist
        }
    }
}

public struct TrackRules: Codable, Equatable, Sendable {
    public let schema = 1
    public var rules: [TrackRule]

    public init(_ rules: [TrackRule] = []) { self.rules = rules }

    public func evaluate(_ track: SeratoTrack?, crate: String? = nil, playlist: String? = nil) -> [TrackRule.Result] {
        guard let track else { return [] }
        return rules.filter { $0.matches(track, crate: crate, playlist: playlist) }.flatMap(\.results)
    }

    /// The track-specific rule goes last, giving the operator's pick priority over generic rules.
    @discardableResult
    public mutating func tag(_ track: SeratoTrack, with preset: UUID) -> Bool {
        guard !track.title.isEmpty, !track.artist.isEmpty else { return false }
        let conditions: [TrackRule.Condition] = [.equals(.title, track.title), .equals(.artist, track.artist)]
        if let index = rules.lastIndex(where: { $0.conditions == conditions }) {
            var rule = rules.remove(at: index)
            rule.enabled = true
            rule.results.removeAll {
                switch $0 {
                case .loadPreset, .loadTaggedPreset: return true
                default: return false
                }
            }
            rule.results.append(.loadPreset(preset))
            rules.append(rule)
        } else {
            rules.append(TrackRule(conditions: conditions, results: [.loadPreset(preset)]))
        }
        return true
    }

    private enum CodingKeys: String, CodingKey { case schema, rules }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        _ = try ControlJSON.checkSchema(fields, key: .schema)
        rules = try fields.decode([TrackRule].self, forKey: .rules)
    }

    public static func load(from url: URL) throws -> Self { try ControlJSON.read(Self.self, from: url) }
    public func save(to url: URL) throws { try ControlJSON.write(self, to: url) }
}
