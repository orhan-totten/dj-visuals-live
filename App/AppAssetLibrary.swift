import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MetalKit
import OOAssets
import OOCore
import OOOutput
import UniformTypeIdentifiers
import os

final class AppAssetLibrary: AssetLibrary, Sendable {
    private let store: ShowStore
    private let assets: OSAllocatedUnfairLock<[StoredAsset]>

    init(store: ShowStore, initial: [StoredAsset]) {
        self.store = store
        assets = OSAllocatedUnfairLock(initialState: initial)
    }

    var all: [StoredAsset] { assets.withLock { $0 } }

    func asset(id: AssetID) -> AssetRecord? { all.first { $0.id == id }?.record }
    func file(_ asset: StoredAsset) -> URL { store.mediaDirectory.appending(path: asset.filename) }

    func importAsset(at url: URL) async throws -> AssetRecord {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let kind: AssetKind
        if type?.conforms(to: .image) == true { kind = .image }
        else if type?.conforms(to: .movie) == true { kind = .video }
        else if ["obj", "stl", "ply", "usdz", "glb", "gltf"].contains(ext) { kind = .model }
        else if ["ttf", "otf"].contains(ext) { kind = .font }
        else if ["fs", "frag", "glsl"].contains(ext) { kind = .shader }
        else { throw ShowStoreError.invalidMedia }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { digest.update(data: chunk) }
        let id = digest.finalize().map { String(format: "%02x", $0) }.joined()
        if let existing = asset(id: id) { return existing }

        var palette: [PaletteColor] = []
        var alpha = false
        if kind == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                  ] as CFDictionary) else { throw ShowStoreError.invalidMedia }
            (palette, alpha) = Self.sampleColors(image)
            try FileManager.default.createDirectory(at: store.snapshotsDirectory, withIntermediateDirectories: true)
            let thumbnail = store.snapshotsDirectory.appending(path: id + ".png")
            if let destination = CGImageDestinationCreateWithURL(thumbnail as CFURL, UTType.png.identifier as CFString,
                                                                  1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }
        }
        let record = AssetRecord(id: id, kind: kind, name: url.deletingPathExtension().lastPathComponent, palette: palette)
        let managed = StoredAsset(record: record, fileExtension: ext, hasAlpha: alpha)
        return try assets.withLock { entries in
            if let existing = entries.first(where: { $0.id == id }) { return existing.record }
            try FileManager.default.createDirectory(at: store.mediaDirectory, withIntermediateDirectories: true)
            let target = file(managed)
            if !FileManager.default.fileExists(atPath: target.path()) {
                try FileManager.default.copyItem(at: url, to: target)
            }
            let updated = entries + [managed]
            try store.write(updated, to: "Library.json")
            entries = updated
            return record
        }
    }

    func texture(for asset: StoredAsset, device: any MTLDevice) async throws -> OutputFrame? {
        guard asset.record.kind == .image else { return nil }
        let texture = try await MTKTextureLoader(device: device).newTexture(URL: file(asset), options: [
            .SRGB: false, .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
        ])
        return OutputFrame(texture: texture, time: .now)
    }

    private static func sampleColors(_ image: CGImage) -> ([PaletteColor], Bool) {
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return ([], false) }
        var alpha = false
        var colors: [SIMD3<Float>] = []
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let opacity = pixels[i + 3]
            if opacity < 250 { alpha = true }
            guard opacity > 32 else { continue }
            let divisor = Float(opacity)
            colors.append(SIMD3(Float(pixels[i]) / divisor, Float(pixels[i + 1]) / divisor, Float(pixels[i + 2]) / divisor))
        }
        colors.sort { luminance($0) < luminance($1) }
        guard !colors.isEmpty else { return ([], alpha) }
        let palette = (0..<5).map { index in
            let color = colors[(colors.count - 1) * (2 * index + 1) / 10]
            return PaletteColor(red: color.x, green: color.y, blue: color.z)
        }
        return (palette, alpha)
    }

    private static func luminance(_ color: SIMD3<Float>) -> Float {
        color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722
    }
}
