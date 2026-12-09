import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import OOAssets

@Test func managedImagesDeduplicateAndPersist() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let jpeg = folder.appending(path: "Poster.jpg")
    let logo = folder.appending(path: "Logo.png")
    try writeImage(jpeg, type: .jpeg, translucent: false)
    try writeImage(logo, type: .png, translucent: true)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))

    async let first = library.importAsset(at: jpeg)
    async let duplicate = library.importAsset(at: jpeg)
    let (photo, repeated) = try await (first, duplicate)
    let emblem = try await library.importAsset(at: logo)
    #expect(photo == repeated)
    #expect(photo.dropDestination == .canvas)
    #expect(emblem.dropDestination == .emblem)
    #expect(photo.palette.count == 5)
    #expect(photo.palette == (try await library.importAsset(at: jpeg)).palette)
    #expect(photo.palette.first!.blue > photo.palette.first!.red)
    #expect(photo.id.count == 64)
    let thumbnail = try #require(library.thumbnailURL(for: emblem))
    #expect(try AssetImages.frame(at: thumbnail).width == 24)
    try library.update(id: emblem.id, tags: ["Sponsor", "Sponsor"], isFavourite: true, folder: "Club")
    let reopened = try ManagedAssetLibrary(root: library.root)
    #expect(reopened.assets(matching: "sponsor", folder: "Club", favouritesOnly: true).map(\.id) == [emblem.id])
    try FileManager.default.removeItem(at: jpeg)
    #expect(FileManager.default.fileExists(atPath: try library.mediaURL(for: photo).path))
}

@Test func sequenceImportUsesNaturalOrderAndContentHash() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let sequence = folder.appending(path: "Frames")
    try FileManager.default.createDirectory(at: sequence, withIntermediateDirectories: false)
    try writeImage(sequence.appending(path: "frame10.png"), type: .png, translucent: true)
    try writeImage(sequence.appending(path: "frame2.png"), type: .png, translucent: false)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    let asset = try await library.importAsset(at: sequence, storage: .reference, sequenceFPS: 24)
    #expect(asset.kind == .imageSequence)
    #expect(asset.metadata?.hasAlpha == true)
    #expect(asset.metadata?.duration == 2.0 / 24.0)
    #expect(try library.mediaURL(for: asset).resolvingSymlinksInPath().path == sequence.resolvingSymlinksInPath().path)
    #expect(try AssetSource.sequenceFrames(in: sequence).map(\.lastPathComponent) == ["frame2.png", "frame10.png"])
    try writeImage(sequence.appending(path: "frame10.png"), type: .png, translucent: false)
    let changed = try await library.importAsset(at: sequence)
    #expect(changed.id != asset.id)
}

@Test(.timeLimit(.minutes(1))) func watchFolderImportsAfterStableScan() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let watched = folder.appending(path: "Watched")
    try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: false)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    let target = watched.appending(path: "Logo.png")
    try writeImage(target, type: .png, translucent: true)
    let events = library.watchFolder(at: watched, interval: .milliseconds(50))
    var iterator = events.makeAsyncIterator()
    guard case let .imported(url, record) = await iterator.next() else {
        Issue.record("Expected a watch-folder import.")
        return
    }
    #expect(url.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path)
    #expect(library.asset(id: record.id) == record)
}

func fixtureFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "OOAssets-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

func writeImage(_ url: URL, type: UTType, translucent: Bool) throws {
    let context = try #require(ImagePixels.context(width: 24, height: 16))
    context.setFillColor(red: 0, green: 0, blue: 0.8, alpha: translucent ? 0.25 : 1)
    context.fill(CGRect(x: 0, y: 0, width: 12, height: 16))
    context.setFillColor(red: 1, green: 0.9, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 12, y: 0, width: 12, height: 16))
    let image = try #require(context.makeImage())
    let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, nil)
    try #require(CGImageDestinationFinalize(writer))
}

@Test func removingAnAssetDeletesItsManagedFilesOnly() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let logo = folder.appending(path: "Logo.png")
    let poster = folder.appending(path: "Poster.jpg")
    try writeImage(logo, type: .png, translucent: true)
    try writeImage(poster, type: .jpeg, translucent: false)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    let managed = try await library.importAsset(at: logo)
    let referenced = try await library.importAsset(at: poster, storage: .reference)
    let media = try library.mediaURL(for: managed)
    let thumb = try #require(library.thumbnailURL(for: managed))

    try library.remove(id: managed.id)
    try library.remove(id: referenced.id)
    #expect(library.allAssets().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: media.path))
    #expect(!FileManager.default.fileExists(atPath: thumb.path))
    #expect(FileManager.default.fileExists(atPath: poster.path), "the user's own file is never deleted")
    #expect(try ManagedAssetLibrary(root: library.root).allAssets().isEmpty)
    #expect(throws: AssetError.self) { try library.remove(id: managed.id) }
}
