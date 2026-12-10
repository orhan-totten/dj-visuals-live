import CoreMIDI
import Foundation
import OOCore

/// Control-side entry point. Media decoding and audio capture are owned by their
/// respective pipelines. The callback delivers every event, including track metadata.
@MainActor
public final class LiveSeratoBridge: @preconcurrency SeratoBridge {
    public private(set) var model: DeckStateModel
    public var onEvent: ((SignalSample<SeratoEvent>) -> Void)?
    public let includesSimulator: Bool

    private let bus: SignalBus
    private let history: HistoryPoller
    private var historyTask: Task<Void, Never>?
    private var midi: ControllerMIDIInput?
    private var midiGeneration = 0
    private var mapper: ControllerMapper?

    public init(bus: SignalBus, roots: [URL] = SessionTailer.defaultRoots,
                model: DeckStateModel = DeckStateModel(), includesSimulator: Bool = false) {
        self.bus = bus
        self.model = model
        self.includesSimulator = includesSimulator
        history = HistoryPoller(roots: roots)
    }

    deinit { historyTask?.cancel() }

    public var processID: Int32? { SeratoProcess.runningPID(includeSimulator: includesSimulator) }

    public func nowPlaying(on deck: DeckID) -> SeratoTrack? { model.nowPlaying[deck] }

    public func listen(to source: MIDIEndpointRef, profile: ControllerProfile) throws {
        let generation = midiGeneration + 1
        let input = try ControllerMIDIInput(source: source) { [weak self] bytes, time in
            DispatchQueue.main.async { [weak self] in
                guard let self, midiGeneration == generation else { return }
                consumeControllerMessage(bytes, at: time)
            }
        }
        midiGeneration = generation
        midi = input
        setControllerProfile(profile)
    }

    public func stopListening() {
        midiGeneration += 1
        midi = nil
        setControllerProfile(nil)
    }

    public func setControllerProfile(_ profile: ControllerProfile?) {
        mapper = profile.map(ControllerMapper.init)
        func decks(_ control: ControllerControl) -> Set<DeckID> {
            Set(profile?.bindings.filter { $0.target.control == control }.compactMap(\.target.deck) ?? [])
        }
        publish(model.setController(transport: decks(.play), faders: decks(.channelFader)), at: .now)
    }

    public func consumeControllerMessage(_ bytes: [UInt8], at time: SignalTime) {
        guard let message = ControllerMIDIMessage(bytes), let input = mapper?.consume(message) else { return }
        publish(model.consume(input, at: time), at: time)
    }

    public func advance(toBeat beat: Double, at time: SignalTime) {
        publish(model.advance(toBeat: beat), at: time)
    }

    /// Artwork stays opt-in. Loading and decoding tag bytes takes place off the main actor.
    public func mediaMetadata(on deck: DeckID, includeArtwork: Bool = true) async -> SeratoMediaMetadata? {
        guard let track = nowPlaying(on: deck), let url = track.file else { return nil }
        let metadata = await Task.detached(priority: .utility) {
            try? TrackMetadataReader().read(from: url, includeArtwork: includeArtwork)
        }.value
        return track == nowPlaying(on: deck) ? metadata : nil
    }

    public func pollHistory() async {
        let updates = await history.poll()
        if !Task.isCancelled, !updates.isEmpty { publish(model.consumeHistory(updates), at: .now) }
    }

    public func startHistory() {
        guard historyTask == nil else { return }
        historyTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollHistory()
                guard self != nil else { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    public func stopHistory() {
        historyTask?.cancel()
        historyTask = nil
    }

    private func publish(_ events: [SeratoEvent], at time: SignalTime) {
        bus.publish(decks: SignalSample(model.state, at: time))
        for event in events {
            switch event {
            case .trackChanged(let deck, _):
                bus.publish(event: SignalSample(SignalEvent(.trackChanged, deck: deck), at: time))
            case .eqKill(let deck, let killed):
                bus.publish(event: SignalSample(SignalEvent(.eqKill, deck: deck, strength: killed ? 1 : 0), at: time))
                if !killed { bus.publish(event: SignalSample(SignalEvent(.drop, deck: deck), at: time)) }
            default: break
            }
            onEvent?(SignalSample(event, at: time))
        }
    }
}

private actor HistoryPoller {
    var tailer: SessionTailer

    init(roots: [URL]) { tailer = SessionTailer(roots: roots) }

    func poll() -> [SessionUpdate] {
        tailer.poll().map { update in
            let entry = update.entry
            let track = entry.track
            guard !entry.ejected, let url = track.file,
                  let metadata = try? TrackMetadataReader().read(from: url, includeArtwork: false)
            else { return update }
            return SessionUpdate(file: update.file, entry: SessionEntry(
                row: entry.row, track: metadata.fillingGaps(in: track), ejected: entry.ejected))
        }
    }
}
