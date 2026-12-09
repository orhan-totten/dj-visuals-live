import Foundation
import Metal
import OOCore

public enum OutputAssignment: String, Codable, Sendable {
    case program, preview, sceneA, sceneB, clean
}

@MainActor
public protocol OutputWindows {
    func toggleOutput()
}

public protocol TextureOutput {
    func publish(_ texture: MTLTexture, at time: SignalTime)
}

public protocol ProgramRecorder: TextureOutput {
    func start(recordingTo url: URL) throws
    func stop() async throws
}
