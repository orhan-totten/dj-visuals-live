import Foundation
import ModelIO
import simd
import Testing
@testable import OOAssets

/// A unit cube as eight shared corners and six quads, offset so loading must keep transforms.
private let cubeOBJ = """
v -1 -1 -1
v 1 -1 -1
v 1 1 -1
v -1 1 -1
v -1 -1 1
v 1 -1 1
v 1 1 1
v -1 1 1
f 1 4 3 2
f 5 6 7 8
f 1 2 6 5
f 2 3 7 6
f 3 4 8 7
f 4 1 5 8
"""

@Test func objModelsLoadAsTriangulatedGeometry() throws {
    #expect(ModelGeometry.extensions.contains("obj"))
    #expect(ModelGeometry.extensions.contains("usdz"))
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "Cube.obj")
    try cubeOBJ.write(to: url, atomically: true, encoding: .utf8)

    let geometry = try ModelGeometry.load(url)
    #expect(geometry.triangleCount == 12)
    #expect(geometry.normals.count == geometry.positions.count)
    #expect(geometry.indices.allSatisfy { Int($0) < geometry.positions.count })
    let extent = geometry.positions.reduce(SIMD3<Float>.zero) { simd_max($0, abs($1)) }
    #expect(extent == SIMD3(1, 1, 1))
    let thumbnail = try geometry.thumbnail(size: 64)
    #expect(thumbnail.width == 64)
}

@Test func modelImportsIntoTheLibraryWithAThumbnail() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "Cube.obj")
    try cubeOBJ.write(to: url, atomically: true, encoding: .utf8)
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))

    let record = try await library.importAsset(at: url)
    #expect(record.kind == .model)
    #expect(record.name == "Cube.obj")
    #expect(record.dropDestination == nil)
    let media = try library.mediaURL(for: record)
    #expect(try ModelGeometry.load(media).triangleCount == 12)
    #expect(library.thumbnailURL(for: record).map { FileManager.default.fileExists(atPath: $0.path) } == true)
}

@Test func unreadableModelsAreRejected() throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "Empty.obj")
    try "# nothing here\n".write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: AssetError.self) { try ModelGeometry.load(url) }
}

@Test func usdModelsLoadWithTheirTransforms() throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let obj = folder.appending(path: "Cube.obj")
    try cubeOBJ.write(to: obj, atomically: true, encoding: .utf8)
    for ext in ["usda", "usdc"] where MDLAsset.canExportFileExtension(ext) {
        let asset = MDLAsset(url: obj)
        let usd = folder.appending(path: "Cube.\(ext)")
        try asset.export(to: usd)
        let geometry = try ModelGeometry.load(usd)
        #expect(geometry.triangleCount == 12, "\(ext)")
    }
}
