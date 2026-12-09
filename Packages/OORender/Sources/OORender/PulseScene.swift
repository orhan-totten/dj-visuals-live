import Foundation
import Metal
import OOCore

/// The Phase 0 scene uses a single Metal clear pass driven by the simulated kick band.
public final class PulseScene: VisualScene {
    public static let descriptor = SceneDescriptor(id: "foundation.pulse", name: "Pulse", category: "Utility")

    private let pass = MTLRenderPassDescriptor()
    private var kick: Double = 0

    public init() {}
    public convenience init(device: MTLDevice, library: MTLLibrary) throws { self.init() }

    public func resize(to: CGSize, scale: Float) {}

    public func update(context: FrameContext) {
        kick = Double(context.signals.audio?.value.kick ?? 0)
    }

    var clearColor: MTLClearColor {
        MTLClearColor(
            red: 0.10 + 0.08 * kick,
            green: 0.17 + 0.23 * kick,
            blue: 0.28 + 0.25 * kick,
            alpha: 1
        )
    }

    public func encode(into commandBuffer: MTLCommandBuffer, target: MTLTexture) {
        let attachment = pass.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = .clear
        attachment.storeAction = .store
        attachment.clearColor = clearColor
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        attachment.texture = nil
    }
}
