import OOAssets
import Testing

@Test func foundationContract() {
    let asset = AssetRecord(id: "hash", kind: .image, name: "Poster")
    #expect(asset.id == "hash")
    #expect(asset.palette.isEmpty)
}
