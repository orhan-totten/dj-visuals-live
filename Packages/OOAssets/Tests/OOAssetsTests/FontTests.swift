import Foundation
import Testing
@testable import OOAssets

private let systemFont = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Academy Engraved LET Fonts.ttf")

@Test(.enabled(if: FileManager.default.fileExists(atPath: systemFont.path), "Needs a macOS supplemental font"))
func fontFilesImportAsFontsWithAThumbnail() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appending(path: "Display.ttf")
    try FileManager.default.copyItem(at: systemFont, to: copy)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    let record = try await library.importAsset(at: copy)
    #expect(record.kind == .font)
    #expect(record.dropDestination == nil)
    #expect(record.palette.isEmpty)
    let stored = try library.mediaURL(for: record)
    #expect(!FontFile.faces(at: stored).isEmpty)
    #expect(FontFile.displayName(at: stored)?.isEmpty == false)
    let thumbnail = try #require(library.thumbnailURL(for: record))
    #expect(try AssetImages.frame(at: thumbnail).width == 256)
}

@Test func fileNamedLikeAFontThatIsNotOneIsRejected() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fake = folder.appending(path: "Fake.otf")
    try Data("not a font".utf8).write(to: fake)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    await #expect(throws: AssetError.self) { try await library.importAsset(at: fake) }
}
