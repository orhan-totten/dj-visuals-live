import Metal
import OOCore
import Testing
@testable import OORender

@Suite struct SceneCatalogTests {
    @Test func catalogIDsAreUnique() {
        let ids = SceneCatalog.descriptors.map(\.id)
        #expect(ids.count == Set(ids).count, "Duplicate scene IDs: \(ids)")
        #expect(ids.count >= 20)
        #expect(ids.first == CanvasScene.descriptor.id)
    }

    @Test func everySceneBuildsAndDrawsAFrame() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let factory = SceneFactory(device: device)
        let queue = try #require(device.makeCommandQueue())
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: RenderFormat.scenePixelFormat, width: 320, height: 180, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead, .shaderWrite]
        description.storageMode = .private
        let target = try #require(device.makeTexture(descriptor: description))
        for descriptor in SceneCatalog.descriptors {
            let scene = try factory.make(sceneID: descriptor.id)
            scene.resize(to: CGSize(width: 320, height: 180), scale: 1)
            let context = FrameContext(signals: SignalSnapshot(), params: [:], time: SignalTime(nanoseconds: 1_000_000_000),
                                       beat: 2, palette: [], assets: [:])
            scene.update(context: context)
            let command = try #require(queue.makeCommandBuffer())
            scene.encode(into: command, target: target)
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed, "\(descriptor.id): \(String(describing: command.error))")
        }
    }

    @Test func unknownSceneThrows() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        #expect(throws: RenderError.self) { try SceneFactory(device: device).make(sceneID: "nope") }
    }
}
