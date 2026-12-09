import Foundation
import Metal
import OOCore

public enum OutputAssignment: String, Codable, CaseIterable, Sendable {
    case program, preview, sceneA, sceneB, clean

    public var label: String {
        switch self {
        case .program: "Program"
        case .preview: "Preview"
        case .sceneA: "Scene A"
        case .sceneB: "Scene B"
        case .clean: "Clean"
        }
    }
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
