import COOSignals

public struct SignalSnapshot: Equatable, Sendable {
    public let audio: SignalSample<AudioFeatures>?
    public let tempo: SignalSample<TempoState>?
    public let decks: SignalSample<DeckState>?
    public let event: SignalSample<SignalEvent>?

    public init(audio: SignalSample<AudioFeatures>? = nil, tempo: SignalSample<TempoState>? = nil,
                decks: SignalSample<DeckState>? = nil, event: SignalSample<SignalEvent>? = nil) {
        self.audio = audio
        self.tempo = tempo
        self.decks = decks
        self.event = event
    }
}

/// Each reader keeps its own prior snapshot. Channels publish independently.
public final class SignalBus: Sendable {
    private let audio = SignalChannel(initial: AudioFeatures())
    private let spectrum = SignalChannel(initial: AudioSpectrum())
    private let tempo = SignalChannel(initial: TempoState())
    private let decks = SignalChannel(initial: DeckState())
    private let event = SignalChannel(initial: SignalEvent(.kick))
    private let events = SignalEvent.Kind.allCases.map { SignalChannel(initial: SignalEvent($0)) }

    public init() {}

    /// Returns false if the channel was busy or already contains a newer timestamp.
    @discardableResult
    public func publish(audio sample: SignalSample<AudioFeatures>) -> Bool { audio.publish(sample) }

    @discardableResult
    public func publish(spectrum sample: SignalSample<AudioSpectrum>) -> Bool { spectrum.publish(sample) }

    @discardableResult
    public func publish(tempo sample: SignalSample<TempoState>) -> Bool { tempo.publish(sample) }

    @discardableResult
    public func publish(decks sample: SignalSample<DeckState>) -> Bool { decks.publish(sample) }

    @discardableResult
    public func publish(event sample: SignalSample<SignalEvent>) -> Bool {
        _ = events[Int(sample.value.kind.rawValue)].publish(sample)
        return event.publish(sample)
    }

    public func latestSpectrum(previous: SignalSample<AudioSpectrum>? = nil) -> SignalSample<AudioSpectrum>? {
        spectrum.read() ?? previous
    }

    public func latestEvent(_ kind: SignalEvent.Kind,
                            previous: SignalSample<SignalEvent>? = nil) -> SignalSample<SignalEvent>? {
        events[Int(kind.rawValue)].read() ?? previous
    }

    public func latestTempo(previous: SignalSample<TempoState>? = nil) -> SignalSample<TempoState>? {
        tempo.read() ?? previous
    }

    public func latestDecks(previous: SignalSample<DeckState>? = nil) -> SignalSample<DeckState>? {
        decks.read() ?? previous
    }

    public func snapshot(previous: SignalSnapshot = SignalSnapshot()) -> SignalSnapshot {
        SignalSnapshot(
            audio: audio.read() ?? previous.audio,
            tempo: tempo.read() ?? previous.tempo,
            decks: decks.read() ?? previous.decks,
            event: event.read() ?? previous.event
        )
    }
}

// All shared memory is owned by the channel and accessed through C11 atomics.
private final class SignalChannel<Value: Sendable & BitwiseCopyable>: @unchecked Sendable {
    private let storage: OpaquePointer
    private let initial: Value

    init(initial: Value) {
        guard let storage = OOSignalChannelCreate(MemoryLayout<Value>.size) else {
            preconditionFailure("Could not allocate signal channel")
        }
        self.storage = storage
        self.initial = initial
    }

    deinit { OOSignalChannelDestroy(storage) }

    func publish(_ sample: SignalSample<Value>) -> Bool {
        withUnsafeBytes(of: sample.value) { bytes in
            OOSignalChannelPublish(storage, sample.timestamp.nanoseconds, bytes.baseAddress)
        }
    }

    func read() -> SignalSample<Value>? {
        var value = initial
        var timestamp: UInt64 = 0
        let isCurrent = withUnsafeMutableBytes(of: &value) { bytes in
            OOSignalChannelRead(storage, &timestamp, bytes.baseAddress)
        }
        guard isCurrent else { return nil }
        return SignalSample(value, at: SignalTime(nanoseconds: timestamp))
    }
}
