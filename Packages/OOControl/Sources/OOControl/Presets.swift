import Foundation
import OOCore

enum ControlJSON {
    static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func read<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    static func checkSchema<Key: CodingKey>(_ fields: KeyedDecodingContainer<Key>, key: Key) throws -> Int {
        let schema = try fields.decodeIfPresent(Int.self, forKey: key) ?? 0
        guard (0...1).contains(schema) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: fields,
                                                   debugDescription: "Unsupported schema \(schema)")
        }
        return schema
    }
}

/// Public bank and pad numbers are one-based. Absolute slot numbers are also one-based.
public struct PresetBanks: Codable, Equatable, Sendable {
    public let schema = 1
    public private(set) var slots: [UUID?]

    public init() { slots = Array(repeating: nil, count: PresetBank.slotCount) }

    public static func slot(bank: Int, pad: Int) -> Int? {
        guard (1...PresetBank.count).contains(bank), (1...PresetBank.padsPerBank).contains(pad) else { return nil }
        return (bank - 1) * PresetBank.padsPerBank + pad
    }

    public subscript(slot slot: Int) -> UUID? {
        get {
            guard (1...PresetBank.slotCount).contains(slot) else { return nil }
            return slots[slot - 1]
        }
        set {
            guard (1...PresetBank.slotCount).contains(slot) else { return }
            slots[slot - 1] = newValue
        }
    }

    public subscript(bank bank: Int, pad pad: Int) -> UUID? {
        get { Self.slot(bank: bank, pad: pad).flatMap { self[slot: $0] } }
        set {
            if let slot = Self.slot(bank: bank, pad: pad) { self[slot: slot] = newValue }
        }
    }

    public func presets(in bank: Int) -> [UUID] {
        guard let first = Self.slot(bank: bank, pad: 1) else { return [] }
        return slots[(first - 1)..<(first - 1 + PresetBank.padsPerBank)].compactMap { $0 }
    }

    private enum CodingKeys: String, CodingKey { case schema, slots }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try ControlJSON.checkSchema(fields, key: .schema)
        slots = try fields.decode([UUID?].self, forKey: .slots)
        if schema == 0, slots.count < PresetBank.slotCount {
            slots += Array(repeating: nil, count: PresetBank.slotCount - slots.count)
        }
        guard slots.count == PresetBank.slotCount else {
            throw DecodingError.dataCorruptedError(forKey: .slots, in: fields,
                                                   debugDescription: "Expected \(PresetBank.slotCount) slots")
        }
    }

    public static func load(from url: URL) throws -> Self { try ControlJSON.read(Self.self, from: url) }
    public func save(to url: URL) throws { try ControlJSON.write(self, to: url) }
}

public struct PresetEntry: Equatable, Identifiable, Sendable {
    public var preset: Preset
    public var folder: String
    public let isFactory: Bool

    public var id: UUID { preset.id }

    public init(_ preset: Preset, folder: String, isFactory: Bool = false) {
        self.preset = preset
        self.folder = folder
        self.isFactory = isFactory
    }

    public var energyRating: Int {
        if let value = preset.energyRating { return min(5, max(1, value)) }
        let params = preset.look.scene.params
        let values = [ParamID.chaos, .heat, .trails].map { id -> Float in
            guard case .scalar(let value) = params[id], value.isFinite else { return 0 }
            return min(1, max(0, value))
        }
        return 1 + Int((values.reduce(0, +) * 4 / 3).rounded())
    }
}

public struct PresetLibrary: Sendable {
    public enum Failure: Error, Equatable { case factoryReadOnly, missingPreset, invalidFolder, duplicateID }

    public private(set) var entries: [PresetEntry]

    public init(entries: [PresetEntry] = []) {
        var seen: Set<UUID> = []
        self.entries = entries.filter { seen.insert($0.id).inserted }
    }

    public subscript(id: UUID) -> PresetEntry? { entries.first { $0.id == id } }

    public func search(_ text: String = "", folder: String? = nil, favouritesOnly: Bool = false,
                       tag: String? = nil) -> [PresetEntry] {
        entries.filter { entry in
            let preset = entry.preset
            return (folder == nil || entry.folder.localizedCaseInsensitiveCompare(folder ?? "") == .orderedSame)
                && (!favouritesOnly || preset.isFavourite)
                && (tag == nil || preset.tags.contains { $0.localizedCaseInsensitiveCompare(tag ?? "") == .orderedSame })
                && (text.isEmpty || ([preset.name, entry.folder] + preset.tags).contains { $0.localizedCaseInsensitiveContains(text) })
        }
    }

    /// The capture callback is supplied by the render/asset owner on the save path.
    @discardableResult
    public mutating func add(_ preset: Preset, folder: String, captureThumbnail: ((Look) throws -> AssetID)? = nil) throws -> PresetEntry {
        guard self[preset.id] == nil else { throw Failure.duplicateID }
        try Self.validate(folder: folder)
        var entry = PresetEntry(preset, folder: folder)
        if let captureThumbnail { entry.preset.thumbnailID = try captureThumbnail(preset.look) }
        entries.append(entry)
        return entry
    }

    @discardableResult
    public mutating func update(_ preset: Preset, captureThumbnail: ((Look) throws -> AssetID)? = nil) throws -> PresetEntry {
        guard let index = entries.firstIndex(where: { $0.id == preset.id }) else { throw Failure.missingPreset }
        guard !entries[index].isFactory else { throw Failure.factoryReadOnly }
        var updated = preset
        if let captureThumbnail { updated.thumbnailID = try captureThumbnail(preset.look) }
        entries[index].preset = updated
        return entries[index]
    }

    public func isDirty(_ look: Look, comparedTo id: UUID) -> Bool { self[id]?.preset.look != look }
    public func revert(to id: UUID) -> Look? { self[id]?.preset.look }

    public static func load(from root: URL, factory: [PresetEntry] = []) throws -> Self {
        let files = FileManager.default
        var library = Self(entries: factory.map { PresetEntry($0.preset, folder: $0.folder, isFactory: true) })
        guard files.fileExists(atPath: root.path) else { return library }
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard properties.isDirectory == true, properties.isSymbolicLink != true else { continue }
            for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
                .sorted(by: { $0.path < $1.path }) where url.pathExtension == "oovpreset" {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let preset = try ControlJSON.read(Preset.self, from: url)
                try library.add(preset, folder: folder.lastPathComponent)
            }
        }
        return library
    }

    /// Look up a preset by ID so imported schema-1 files keep their filename on update.
    public func save(_ id: UUID, to root: URL) throws {
        guard let entry = self[id] else { throw Failure.missingPreset }
        guard !entry.isFactory else { throw Failure.factoryReadOnly }
        try Self.validate(folder: entry.folder)
        let folder = root.appendingPathComponent(entry.folder, isDirectory: true)
        let files = FileManager.default
        let existing = files.fileExists(atPath: folder.path)
            ? try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) : []
        let matching = try existing.first { url in
            guard url.pathExtension == "oovpreset",
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return false }
            return try ControlJSON.read(Preset.self, from: url).id == id
        }
        try ControlJSON.write(entry.preset, to: matching ?? folder.appendingPathComponent("\(id).oovpreset"))
    }

    private static func validate(folder: String) throws {
        guard !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/"), !folder.contains("\0")
        else { throw Failure.invalidFolder }
    }
}
