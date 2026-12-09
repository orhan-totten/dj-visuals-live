import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MetalKit
import OOAssets
import OOCore
import OOOutput
import OORender
import UniformTypeIdentifiers
import os

/// The app's view of W5's managed library: imports, thumbnails, stills and video players.
final class AppAssetLibrary: Sendable {
    let managed: ManagedAssetLibrary
    private let legacyFolder: URL?

    /// Moves a Phase 0 `Library.json` (and its media folder) aside so the managed library can own
    /// those paths; call `migrateLegacy()` afterwards to re-import the old files.
    init(store: ShowStore) throws {
        let index = store.root.appending(path: "Library.json")
        var legacy: URL?
        if let data = try? Data(contentsOf: index),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["assets"] == nil {
            let stamp = Int(Date.now.timeIntervalSince1970)
            let folder = store.root.appending(path: "Legacy-\(stamp)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: index, to: folder.appending(path: "Library.json"))
            if FileManager.default.fileExists(atPath: store.mediaDirectory.path(percentEncoded: false)) {
                try FileManager.default.moveItem(at: store.mediaDirectory, to: folder.appending(path: "Media"))
            }
            legacy = folder
        }
        legacyFolder = legacy
        managed = try ManagedAssetLibrary(root: store.root)
    }

    var all: [StoredAsset] { managed.allAssets().map(StoredAsset.init) }

    func asset(id: AssetID) -> AssetRecord? { managed.asset(id: id) }

    /// Re-imports media from a moved-aside Phase 0 library. Returns the number imported.
    func migrateLegacy() async -> Int {
        guard let media = legacyFolder?.appending(path: "Media"),
              let files = try? FileManager.default.contentsOfDirectory(at: media, includingPropertiesForKeys: nil) else { return 0 }
        var count = 0
        for file in files where !file.lastPathComponent.hasPrefix(".") {
            if (try? await managed.importAsset(at: file)) != nil { count += 1 }
        }
        return count
    }

    func importAsset(at url: URL) async throws -> AssetRecord {
        try await managed.importAsset(at: url)
    }

    func remove(_ asset: StoredAsset) throws { try managed.remove(id: asset.id) }

    func thumbnail(for asset: StoredAsset) -> URL? { managed.thumbnailURL(for: asset.record) }

    /// A still texture for images, nil for moving media (use `player`).
    func texture(for asset: StoredAsset, device: any MTLDevice) async throws -> OutputFrame? {
        guard asset.record.kind == .image, !asset.isMoving else { return nil }
        let url = try managed.mediaURL(for: asset.record)
        let texture = try await MTKTextureLoader(device: device).newTexture(URL: url, options: [
            .SRGB: false, .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
        ])
        return OutputFrame(texture: texture, time: .now)
    }

    /// A GPU mesh for a 3D model, built on a background task.
    func mesh(for asset: StoredAsset, device: any MTLDevice) async throws -> ObjectMesh? {
        guard asset.record.kind == .model else { return nil }
        let url = try managed.mediaURL(for: asset.record)
        let box = SendableDevice(device)
        return try await Task.detached(priority: .userInitiated) {
            let geometry = try ModelGeometry.load(url)
            return try ObjectMesh(device: box.device, positions: geometry.positions, indices: geometry.indices,
                                  normals: geometry.normals)
        }.value
    }

    /// A pre-rolled decoder for video, image sequences and animated GIFs.
    func player(for asset: StoredAsset, device: any MTLDevice) async throws -> MediaTexturePlayer? {
        guard asset.isMoving else { return nil }
        return try await MediaTexturePlayer.preroll(asset: asset.record, in: managed, device: device)
    }
}

/// MTLDevice is thread-safe; this lets one cross into a detached loading task.
private struct SendableDevice: @unchecked Sendable {
    let device: any MTLDevice
    init(_ device: any MTLDevice) { self.device = device }
}
