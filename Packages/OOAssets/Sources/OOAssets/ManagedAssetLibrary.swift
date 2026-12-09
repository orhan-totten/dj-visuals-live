import Foundation
import OOCore
import os

public final class ManagedAssetLibrary: AssetLibrary, Sendable {
    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "OnOneVisuals", directoryHint: .isDirectory)
    }

    public let root: URL
    private let records: OSAllocatedUnfairLock<[AssetID: AssetRecord]>
    private let writer = OSAllocatedUnfairLock(initialState: ())

    public init(root: URL = ManagedAssetLibrary.defaultRoot) throws {
        self.root = root.standardizedFileURL
        for directory in ["Media", "Thumbs", ".Import"] {
            try FileManager.default.createDirectory(at: self.root.appending(path: directory),
                                                    withIntermediateDirectories: true)
        }
        let index = self.root.appending(path: "Library.json")
        let document: LibraryDocument
        if FileManager.default.fileExists(atPath: index.path) {
            document = try JSONDecoder().decode(LibraryDocument.self, from: Data(contentsOf: index))
        } else {
            document = LibraryDocument(assets: [])
            try Self.save(document, to: index)
        }
        guard document.schema == 1 else { throw AssetError.unsupportedSchema(document.schema) }
        var loaded: [AssetID: AssetRecord] = [:]
        for asset in document.assets {
            guard loaded.updateValue(asset, forKey: asset.id) == nil else {
                throw AssetError.invalidMedia("Duplicate ID in Library.json: \(asset.id)")
            }
        }
        self.records = OSAllocatedUnfairLock(initialState: loaded)
    }

    public func asset(id: AssetID) -> AssetRecord? {
        records.withLock { $0[id] }
    }

    public func allAssets() -> [AssetRecord] {
        let snapshot = records.withLock { Array($0.values) }
        return snapshot.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    public func assets(matching query: String = "", tags: Set<String> = [],
                       folder: String? = nil, favouritesOnly: Bool = false) -> [AssetRecord] {
        allAssets().filter { asset in
            let assetTags = asset.tags ?? []
            return (query.isEmpty || asset.name.localizedCaseInsensitiveContains(query)
                    || assetTags.contains { $0.localizedCaseInsensitiveContains(query) })
                && tags.isSubset(of: assetTags)
                && (folder == nil || asset.folder == folder)
                && (!favouritesOnly || asset.isFavourite == true)
        }
    }

    @discardableResult
    public func update(id: AssetID, tags: [String], isFavourite: Bool, folder: String?) throws -> AssetRecord {
        try writer.withLock { _ in
            var updated = records.withLock { $0 }
            guard var asset = updated[id] else { throw AssetError.missingAsset(id) }
            asset.tags = Array(Set(tags.filter { !$0.isEmpty })).sorted()
            asset.isFavourite = isFavourite
            asset.folder = folder
            updated[id] = asset
            try save(updated)
            return asset
        }
    }

    /// Removes an asset from the library. Managed media and the thumbnail are deleted;
    /// referenced files outside the library are left where they are.
    public func remove(id: AssetID) throws {
        try writer.withLock { _ in
            var updated = records.withLock { $0 }
            guard let asset = updated.removeValue(forKey: id) else { throw AssetError.missingAsset(id) }
            try save(updated)
            if asset.storage == .managed, let path = asset.mediaPath, Self.isRelative(path), path.hasPrefix("Media/") {
                let top = path.split(separator: "/").prefix(2).joined(separator: "/")
                try? FileManager.default.removeItem(at: root.appending(path: top))
            }
            if let thumb = thumbnailURL(for: asset) { try? FileManager.default.removeItem(at: thumb) }
        }
    }

    public func mediaURL(for asset: AssetRecord) throws -> URL {
        guard let path = asset.mediaPath else { throw AssetError.missingAsset(asset.id) }
        if asset.storage == .reference, path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        guard Self.isRelative(path), path.hasPrefix("Media/") else { throw AssetError.missingAsset(asset.id) }
        return root.appending(path: path)
    }

    public func thumbnailURL(for asset: AssetRecord) -> URL? {
        guard let path = asset.thumbnailPath, Self.isRelative(path), path.hasPrefix("Thumbs/") else { return nil }
        return root.appending(path: path)
    }

    public func importAsset(at url: URL) async throws -> AssetRecord {
        try await importAsset(at: url, storage: .managed)
    }

    public func importAsset(at url: URL, storage: AssetStorage, sequenceFPS: Double = 30) async throws -> AssetRecord {
        let startedAccess = url.startAccessingSecurityScopedResource()
        defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
        let staging = try makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }
        let prepared = try await prepare(url, in: staging, storage: storage, sequenceFPS: sequenceFPS)
        try Task.checkCancellation()
        return try install([prepared])[0]
    }

    func makeStagingDirectory() throws -> URL {
        let url = root.appending(path: ".Import/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    func prepare(_ url: URL, in staging: URL, storage: AssetStorage,
                 sequenceFPS: Double, displayName: String? = nil) async throws -> PreparedAsset {
        let input = try AssetSource.describe(url)
        let copy = staging.appending(path: "source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
        for member in input.members {
            try Task.checkCancellation()
            try FileManager.default.copyItem(at: member.url, to: copy.appending(path: member.name))
        }
        let captured = input.rebase(to: copy)
        let id = try captured.hash()
        if storage == .reference, try input.hash() != id {
            throw AssetError.changedAsset(id)
        }
        let preview = try await captured.preview(sequenceFPS: sequenceFPS)
        let thumb = staging.appending(path: "thumb.png")
        try AssetImages.writePNG(preview.thumbnail, to: thumb)
        let ext = input.entry.pathExtension.lowercased()
        let managedName = input.isGroup ? id : "\(id).\(ext)"
        let managedPath = input.isGroup && input.kind != .imageSequence
            ? "Media/\(managedName)/\(input.entry.lastPathComponent)" : "Media/\(managedName)"
        return PreparedAsset(
            record: AssetRecord(id: id, kind: input.kind, name: displayName ?? url.lastPathComponent,
                                palette: preview.palette, metadata: preview.metadata,
                                mediaPath: storage == .reference ? url.standardizedFileURL.path : managedPath,
                                thumbnailPath: "Thumbs/\(id).png", storage: storage),
            payload: input.isGroup ? copy : captured.entry, thumbnail: thumb, managedName: managedName
        )
    }

    func install(_ prepared: [PreparedAsset]) throws -> [AssetRecord] {
        try writer.withLock { _ in
            var updated = records.withLock { $0 }
            let before = updated
            var created: [URL] = []
            var result: [AssetRecord] = []
            do {
                for item in prepared {
                    let record = item.record
                    if let existing = updated[record.id],
                       let url = try? mediaURL(for: existing),
                       FileManager.default.fileExists(atPath: url.path),
                       !(existing.storage == .reference && record.storage == .managed) {
                        result.append(existing)
                        continue
                    }
                    if record.storage == .managed {
                        let target = root.appending(path: "Media/\(item.managedName)")
                        // A prior interrupted install can leave a payload without a library entry.
                        if !FileManager.default.fileExists(atPath: target.path) {
                            try FileManager.default.moveItem(at: item.payload, to: target)
                            created.append(target)
                        } else {
                            let entry = try mediaURL(for: record)
                            guard try AssetSource.describe(entry).hash() == record.id else {
                                throw AssetError.changedAsset(record.id)
                            }
                        }
                    }
                    if let target = thumbnailURL(for: record), !FileManager.default.fileExists(atPath: target.path) {
                        try FileManager.default.moveItem(at: item.thumbnail, to: target)
                        created.append(target)
                    }
                    var merged = record
                    if let existing = updated[record.id] {
                        merged.tags = existing.tags
                        merged.isFavourite = existing.isFavourite
                        merged.folder = existing.folder
                    }
                    updated[record.id] = merged
                    result.append(merged)
                }
                if updated != before {
                    try save(updated)
                }
            } catch {
                for url in created.reversed() { try? FileManager.default.removeItem(at: url) }
                throw error
            }
            return result
        }
    }

    static func isRelative(_ path: String) -> Bool {
        !path.contains("\\") && !path.contains("\0") && path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func save(_ assets: [AssetID: AssetRecord]) throws {
        try Self.save(LibraryDocument(assets: assets.values.sorted { $0.id < $1.id }),
                      to: root.appending(path: "Library.json"))
        records.withLock { $0 = assets }
    }

    private static func save(_ document: LibraryDocument, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: url, options: .atomic)
    }
}

private struct LibraryDocument: Codable {
    var schema = 1
    let assets: [AssetRecord]
}

struct PreparedAsset {
    var record: AssetRecord
    let payload: URL
    let thumbnail: URL
    let managedName: String
}
