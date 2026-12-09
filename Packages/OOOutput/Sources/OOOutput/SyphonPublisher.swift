import CSyphon
import Metal

/// Create and use on the output's serial render queue. The sender is retired
/// after the last command buffer using it completes.
public final class SyphonPublisher {
    private let server: OOOutputMetalServer
    public let name: String

    public init?(name: String, device: any MTLDevice) {
        guard let server = OOOutputMetalServer(name: name, device: device) else { return nil }
        self.server = server
        self.name = name
    }

    public var hasClients: Bool { server.hasClients }

    public func encode(_ frame: OutputFrame, into buffer: any MTLCommandBuffer) {
        server.copyFrame(frame.texture, into: buffer)
        buffer.addCompletedHandler { @Sendable _ in withExtendedLifetime(frame) {} }
    }
}
