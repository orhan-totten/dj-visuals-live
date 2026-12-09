import Foundation
import Metal
import OOCore

public protocol FrameGraph {
    func resize(to size: CGSize, scale: Float)
    func encode(context: FrameContext, into commandBuffer: MTLCommandBuffer, target: MTLTexture)
}

public enum RenderFormat {
    public static let programPixelFormat: MTLPixelFormat = .bgra8Unorm
    public static let scenePixelFormat: MTLPixelFormat = .rgba16Float
    public static let sceneMode: ParamID = "mode"
    public static let particleScale: ParamID = "render.particleScale"
}
