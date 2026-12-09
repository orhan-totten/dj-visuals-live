import OOCore

public struct AudioInput: Equatable, Sendable {
    public enum Kind: Sendable { case processTap, device }

    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public protocol AudioCapture {
    func availableInputs() throws -> [AudioInput]
    func start(input: AudioInput) throws
    func stop()
}

public protocol AudioAnalysis {
    func analyze(_ samples: UnsafeBufferPointer<Float>, at time: SignalTime)
}
