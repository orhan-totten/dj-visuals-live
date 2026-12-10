import CoreGraphics
import Foundation
import OOAssets
import OOControl
import OOCore
import OOOutput
import OORender

enum FlashPolicy: String, Codable, CaseIterable, Sendable {
    case strict, standard, off

    var label: String {
        switch self {
        case .strict: "Strict"
        case .standard: "Standard"
        case .off: "Off (I accept responsibility)"
        }
    }

    /// The frame graph's limiter setting for this policy.
    var limitMode: FlashLimitMode {
        switch self {
        case .strict: .strict
        case .standard: .standard
        case .off: .off
        }
    }
}

struct DisplayLayout: Codable, Equatable, Sendable {
    var outputs: [OutputConfiguration]
    var active: Set<String>
}

struct ShowSettings: Codable, Equatable, Sendable {
    var audioSource = "simulator"
    var gain: Float = 1
    var autoGain = false
    var avOffset: Double = 0
    var phraseBars = 8
    var morphSeconds: Double = 1.5
    var liveEdit = false
    var flashPolicy = FlashPolicy.strict
    var layouts: [String: DisplayLayout] = [:]
    var recording = RecordingOptions()
    var recordingDisplay: String?
    var recordingFolder: URL?
    var completedOnboarding = false
    var programChangeChannel = 1
    /// "auto" (match the connected device), "learned" (crossfader/faders learned by hand) or a profile ID.
    var controllerProfile = "auto"
    var autoPilot = AutoPilotSettings()
    /// Render rate in frames per second; 0 matches the display. 30 saves battery.
    var frameRate = 30
    static let frameRates = [24, 30, 60, 0]
    /// Phone/iPad preset remote over the local network. Off unless turned on.
    var remoteEnabled = false
    /// A tap on the remote goes straight to the screen (true) or into Preview (false).
    var remoteGoesLive = true
    /// The six-digit pairing code; made when the remote is first turned on.
    var remoteCode = ""
    /// Shuffle and Auto pick palettes only from your own (a brand night stays on brand).
    var ownPalettesOnly = false
}

struct AutoPilotSettings: Codable, Equatable, Sendable {
    var mode: AutoPilotMode = .off
    var pool: PresetPool = .shuffleScenes
    var energyAware = true
}

struct Banks: Codable, Equatable, Sendable {
    var slots: [Int: UUID] = [:]

    static func slot(bank: Int, pad: Int) -> Int {
        bank * PresetBank.padsPerBank + pad
    }
}

struct WorkingShow: Codable, Equatable, Sendable {
    var preview: Look
    var program: Look
    var savedProgram: Look
    var bank = 0
    var selectedPreset: UUID?
    var isCleanShutdown = false

    init(look: Look) {
        preview = look
        program = look
        savedProgram = look
    }
}

struct StoredAsset: Equatable, Identifiable, Sendable {
    let record: AssetRecord
    var id: AssetID { record.id }
    var hasAlpha: Bool { record.metadata?.hasAlpha == true }
    /// Video, image sequences and multi-frame images (GIF) play through a decoder.
    var isMoving: Bool {
        record.kind == .video || record.kind == .imageSequence || (record.metadata?.frameCount ?? 1) > 1
    }

    init(_ record: AssetRecord) { self.record = record }
}

enum ShowStoreError: LocalizedError {
    case unsupportedSchema(Int), invalidMedia, invalidArchive

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let schema): "This show uses unsupported schema \(schema)."
        case .invalidMedia: "The selected media type could not be imported."
        case .invalidArchive: "The show archive is missing required files or contains invalid entries."
        }
    }
}

/// Each logical document carries its own version. Decode older schema-1 documents
/// using per-file defaults when adding settings. Rename/replace writes atomically.
struct ShowStore: Sendable {
    let root: URL

    init(root: URL = URL.applicationSupportDirectory.appending(path: "OnOneVisuals", directoryHint: .isDirectory)) {
        self.root = root
    }

    var presetsDirectory: URL { root.appending(path: "Presets/User", directoryHint: .isDirectory) }
    var mediaDirectory: URL { root.appending(path: "Media", directoryHint: .isDirectory) }
    var snapshotsDirectory: URL { root.appending(path: "Thumbs", directoryHint: .isDirectory) }

    var defaultRecordingDirectory: URL {
        URL.moviesDirectory.appending(path: "OnOneVisuals", directoryHint: .isDirectory)
    }

    func read<Value: Codable>(_ type: Value.Type, from file: String) throws -> Value? {
        let url = root.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let data = try Data(contentsOf: url)
        let version = try JSONDecoder().decode(Schema.self, from: data)
        guard version.schema == 1 else { throw ShowStoreError.unsupportedSchema(version.schema) }
        return try JSONDecoder().decode(Document<Value>.self, from: data).data
    }

    func write<Value: Codable>(_ value: Value, to file: String) throws {
        try writeJSON(Document(data: value), to: root.appending(path: file))
    }

    func presets() throws -> [Preset] {
        let folder = root.appending(path: "Presets", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return [] }
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                   options: [.skipsHiddenFiles])
        return try (files?.allObjects.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "oovpreset" }
            .map { try JSONDecoder().decode(Preset.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(_ preset: Preset) throws {
        try writeJSON(preset, to: presetsDirectory.appending(path: preset.id.uuidString + ".oovpreset"))
    }

    func delete(_ preset: Preset) throws {
        let url = presetsDirectory.appending(path: preset.id.uuidString + ".oovpreset")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        if let thumb = preset.thumbnailID {
            try? FileManager.default.removeItem(at: snapshotsDirectory.appending(path: thumb + ".png"))
        }
    }

    private func writeJSON<Value: Encodable>(_ value: Value, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private struct Schema: Decodable { let schema: Int }
    private struct Document<Value: Codable>: Codable {
        var schema = 1
        var data: Value
    }
}

extension ShowSettings {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        audioSource = try values.decodeIfPresent(String.self, forKey: .audioSource) ?? audioSource
        gain = try values.decodeIfPresent(Float.self, forKey: .gain) ?? gain
        autoGain = try values.decodeIfPresent(Bool.self, forKey: .autoGain) ?? autoGain
        avOffset = try values.decodeIfPresent(Double.self, forKey: .avOffset) ?? avOffset
        phraseBars = try values.decodeIfPresent(Int.self, forKey: .phraseBars).flatMap { [8, 16, 32].contains($0) ? $0 : nil } ?? phraseBars
        morphSeconds = try values.decodeIfPresent(Double.self, forKey: .morphSeconds) ?? morphSeconds
        liveEdit = try values.decodeIfPresent(Bool.self, forKey: .liveEdit) ?? liveEdit
        flashPolicy = try values.decodeIfPresent(FlashPolicy.self, forKey: .flashPolicy) ?? flashPolicy
        layouts = try values.decodeIfPresent([String: DisplayLayout].self, forKey: .layouts) ?? layouts
        recording = try values.decodeIfPresent(RecordingOptions.self, forKey: .recording) ?? recording
        recordingDisplay = try values.decodeIfPresent(String.self, forKey: .recordingDisplay)
        recordingFolder = try values.decodeIfPresent(URL.self, forKey: .recordingFolder)
        completedOnboarding = try values.decodeIfPresent(Bool.self, forKey: .completedOnboarding) ?? completedOnboarding
        programChangeChannel = min(16, max(1, try values.decodeIfPresent(Int.self, forKey: .programChangeChannel) ?? programChangeChannel))
        controllerProfile = try values.decodeIfPresent(String.self, forKey: .controllerProfile) ?? controllerProfile
        autoPilot = (try? values.decodeIfPresent(AutoPilotSettings.self, forKey: .autoPilot)) ?? autoPilot
        frameRate = try values.decodeIfPresent(Int.self, forKey: .frameRate)
            .flatMap { Self.frameRates.contains($0) ? $0 : nil } ?? frameRate
        remoteEnabled = try values.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? remoteEnabled
        remoteGoesLive = try values.decodeIfPresent(Bool.self, forKey: .remoteGoesLive) ?? remoteGoesLive
        remoteCode = try values.decodeIfPresent(String.self, forKey: .remoteCode) ?? remoteCode
        ownPalettesOnly = try values.decodeIfPresent(Bool.self, forKey: .ownPalettesOnly) ?? ownPalettesOnly
    }
}
