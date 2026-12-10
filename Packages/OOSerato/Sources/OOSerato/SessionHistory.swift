import Foundation
import OOCore
import OSLog

public struct SessionEntry: Equatable, Sendable {
    public let row: UInt32?
    public let track: SeratoTrack
    public let ejected: Bool

    public init(row: UInt32? = nil, track: SeratoTrack, ejected: Bool = false) {
        self.row = row
        self.track = track
        self.ejected = ejected
    }
}

/// Legacy Serato History/Sessions format. A short final chunk is expected during writes.
public struct SessionHistoryReader: SeratoSessionReader, Sendable {
    private static let log = Logger(subsystem: OOLog.subsystem, category: "SeratoHistory")

    // Observed ADAT field numbers, including fields unused by the bridge.
    private static let knownFields: Set<UInt32> = [
        1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23,
        28, 29, 31, 33, 37, 39, 45, 48, 50, 51, 52, 53, 63, 64, 70,
    ]

    public init() {}

    public func readTracks(from data: Data) throws -> [SeratoTrack] {
        readEntries(from: data).map(\.track)
    }

    public func readEntries(from data: Data, volume: URL? = nil) -> [SessionEntry] {
        var reader = BinaryReader(data)
        var entries: [SessionEntry] = []
        while let chunk = reader.chunk() {
            switch String(decoding: chunk.type, as: UTF8.self) {
            case "vrsn": break
            case "oent":
                var children = BinaryReader(chunk.payload)
                while let child = children.chunk() {
                    if child.type == Data("adat".utf8) {
                        if let entry = readRecord(child.payload, volume: volume) { entries.append(entry) }
                    } else {
                        logUnknown(child.type)
                    }
                }
            default: logUnknown(chunk.type)
            }
        }
        return entries
    }

    private func logUnknown(_ bytes: Data) {
        Self.log.debug("Skipping history chunk \(String(decoding: bytes, as: UTF8.self), privacy: .public)")
    }

    private func readRecord(_ payload: Data, volume: URL?) -> SessionEntry? {
        var reader = BinaryReader(payload)
        var fields: [UInt32: Data] = [:]
        while reader.remaining > 0 {
            guard let key = reader.uint32(), let count = reader.uint32(),
                  let value = reader.take(Int(count)) else { return nil }
            if Self.knownFields.contains(key) {
                fields[key] = value
            } else {
                Self.log.debug("Skipping history field \(key)")
            }
        }

        func string(_ key: UInt32) -> String? {
            guard let bytes = fields[key], bytes.count.isMultiple(of: 2),
                  let decoded = String(data: bytes, encoding: .utf16BigEndian) else { return nil }
            let result = decoded.trimmingCharacters(in: .controlCharacters)
            return result.isEmpty ? nil : result
        }
        func integer(_ key: UInt32) -> UInt32? {
            guard let bytes = fields[key], bytes.count == 4 else { return nil }
            var field = BinaryReader(bytes)
            return field.uint32()
        }

        let path = string(2) ?? string(4).map { name in
            string(3).map { $0 + "/" + name } ?? name
        }
        let file = path.flatMap { path in
            if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
            if path.contains("://") { return nil }
            return volume?.appendingPathComponent(path)
        }
        let title = string(6) ?? file?.deletingPathExtension().lastPathComponent ?? ""
        let artist = string(7) ?? ""
        guard !title.isEmpty || !artist.isEmpty || path != nil else { return nil }

        let deck: DeckID?
        switch integer(31) {
        case 1: deck = .a
        case 2: deck = .b
        case 3: deck = .c
        case 4: deck = .d
        default: deck = nil
        }
        let bpm = (integer(15).map(Double.init) ?? string(15).flatMap(Double.init))
            .flatMap { $0.isFinite && $0 > 0 && $0 <= 1_000 ? $0 : nil }
        let start = integer(28).flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
        return SessionEntry(row: integer(1), track: SeratoTrack(
            deck: deck, title: title, artist: artist, album: string(8), genre: string(9),
            bpm: bpm, key: string(51), comment: string(17), grouping: string(19),
            file: file, startedAt: start
        ), ejected: integer(70) == 1)
    }
}

public struct SessionUpdate: Equatable, Sendable {
    public let file: URL
    public let entry: SessionEntry

    public init(file: URL, entry: SessionEntry) {
        self.file = file
        self.entry = entry
    }
}

/// Polls the most recently modified session. Taking a fresh snapshot on change also
/// catches in-place row updates, file replacement and truncation.
public struct SessionTailer: Sendable {
    public static var defaultRoots: [URL] {
        [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/_Serato_")]
    }

    public let roots: [URL]
    private let reader = SessionHistoryReader()
    private var previousFile: FileStamp?
    private var rows: [RowKey: SessionEntry] = [:]

    public init(roots: [URL] = Self.defaultRoots) { self.roots = roots }

    public mutating func poll() -> [SessionUpdate] {
        guard let latest = latestFile() else { return [] }
        guard latest != previousFile else { return [] }
        guard let bytes = try? Data(contentsOf: latest.url) else { return [] }
        let volume = volumeRoot(for: latest.root)
        let entries = reader.readEntries(from: bytes, volume: volume)
        let sameSession = latest.url.path == previousFile?.url.path
        // Keep the prior rows through an incomplete rewrite or temporary truncation.
        // Do not cache a suspicious stamp, so the same file can be retried.
        if latest.size > 0, entries.isEmpty, sameSession, !rows.isEmpty { return [] }
        let previousRows = sameSession ? rows : [:]
        var currentRows: [RowKey: SessionEntry] = [:]
        var updates: [SessionUpdate] = []
        for (index, entry) in entries.enumerated() {
            let key = entry.row.map(RowKey.id) ?? .position(index)
            currentRows[key] = entry
            if previousRows[key] != entry { updates.append(SessionUpdate(file: latest.url, entry: entry)) }
        }
        if sameSession && currentRows.count < rows.count {
            // A writer may be rebuilding the file. Remember missing rows until they
            // reappear to avoid reporting previously observed tracks again.
            currentRows.merge(rows) { current, _ in current }
        }
        rows = currentRows
        previousFile = latest
        return updates
    }

    private enum RowKey: Hashable, Sendable { case id(UInt32), position(Int) }

    private struct FileStamp: Equatable, Sendable {
        let url: URL
        let root: URL
        let modified: Date
        let size: Int
        let inode: UInt64
    }

    private func latestFile() -> FileStamp? {
        let manager = FileManager.default
        return roots.flatMap { root -> [FileStamp] in
            let directory = root.appendingPathComponent("History/Sessions", isDirectory: true)
            let urls = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])) ?? []
            return urls.compactMap { url in
                guard url.pathExtension.lowercased() == "session",
                      let attrs = try? manager.attributesOfItem(atPath: url.path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      let date = attrs[.modificationDate] as? Date,
                      let size = attrs[.size] as? Int,
                      let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
                return FileStamp(url: url, root: root, modified: date, size: size, inode: inode)
            }
        }.max { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
            return lhs.url.path.compare(rhs.url.path, options: .numeric) == .orderedAscending
        }
    }

    private func volumeRoot(for root: URL) -> URL {
        let parts = root.standardizedFileURL.pathComponents
        if parts.count >= 3, parts[1] == "Volumes" {
            return URL(fileURLWithPath: "/Volumes", isDirectory: true)
                .appendingPathComponent(parts[2], isDirectory: true)
        }
        return URL(fileURLWithPath: "/", isDirectory: true)
    }
}
