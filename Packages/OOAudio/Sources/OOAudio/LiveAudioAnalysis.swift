import Foundation
import OOCore

public struct AudioAnalysisSettings: Equatable, Sendable {
    public let inputGainDB: Float
    public let automaticGain: Bool
    public let inputEQ: ClosedRange<Double>
    public let buildBars: Int
    /// How hard the visuals react, applied after the levels are normalised: 0 is no reaction,
    /// 1 the full adaptive range, 2 twice as much. Gain alone cannot calm a quiet input because
    /// normalisation stretches whatever level arrives to the full range.
    public let sensitivity: Float

    public init(inputGainDB: Float = 0, automaticGain: Bool = false,
                inputEQ: ClosedRange<Double> = 20...20_000, buildBars: Int = 8, sensitivity: Float = 1) {
        self.sensitivity = sensitivity.isFinite ? max(0, min(2, sensitivity)) : 1
        self.inputGainDB = inputGainDB.isFinite ? max(-24, min(24, inputGainDB)) : 0
        self.automaticGain = automaticGain
        let low = max(0, min(20_000, inputEQ.lowerBound))
        self.inputEQ = low...max(low, min(20_000, inputEQ.upperBound))
        self.buildBars = buildBars == 16 ? 16 : 8
    }

    /// The features as the visuals should see them at this sensitivity.
    public func scaled(_ features: AudioFeatures) -> AudioFeatures {
        guard sensitivity != 1 else { return features }
        var out = features
        let scale = { (value: Float) in min(1, max(0, value * sensitivity)) }
        out.rms = scale(out.rms)
        out.peak = scale(out.peak)
        out.energy = scale(out.energy)
        out.sub = scale(out.sub)
        out.kick = scale(out.kick)
        out.bass = scale(out.bass)
        out.lowMid = scale(out.lowMid)
        out.snareBody = scale(out.snareBody)
        out.vocal = scale(out.vocal)
        out.presence = scale(out.presence)
        out.hatsAir = scale(out.hatsAir)
        out.inputEQ = scale(out.inputEQ)
        out.build = scale(out.build)
        return out
    }
}

/// One consumer for a PCM buffer. FFT, onset detection and publication run on its analysis queue.
public final class LiveAudioAnalysis: AudioAnalysis, @unchecked Sendable {
    public let buffer: PCMBuffer
    public let bus: SignalBus
    private let queue = DispatchQueue(label: "com.onone.visuals.audio.analysis", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var configuration: AudioAnalysisSettings
    private var analyzer: FeatureAnalyzer?
    private var lastFrame: SignalTime?
    private var lastIdlePublication: SignalTime?
    private var scratch = [PCMBuffer.Frame](repeating: PCMBuffer.Frame(), count: 1_024)

    public init(buffer: PCMBuffer, bus: SignalBus, settings: AudioAnalysisSettings = AudioAnalysisSettings()) {
        self.buffer = buffer
        self.bus = bus
        configuration = settings
    }

    deinit { timer?.cancel() }

    public var settings: AudioAnalysisSettings {
        get { queue.sync { configuration } }
        set { queue.sync { configuration = newValue } }
    }

    public func start() {
        queue.sync {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(250))
            timer.setEventHandler { @Sendable [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            analyzer = nil
            lastFrame = nil
            lastIdlePublication = nil
        }
    }

    /// Synchronously consume a bounded batch for offline playback or fixture tests.
    @discardableResult
    public func drain() -> Int { queue.sync { drainBatch() } }

    /// Synchronously analyze 48 kHz mono. The timestamp identifies the first frame.
    public func analyze(_ samples: UnsafeBufferPointer<Float>, at time: SignalTime) {
        analyze(left: samples, sampleRate: 48_000, at: time)
    }

    /// Offline and simulator entry point. Feed time-ordered PCM on a single source timeline.
    public func analyze(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>? = nil,
                        sampleRate: Double, at time: SignalTime) {
        guard (8_000...384_000).contains(sampleRate) else { return }
        let right = right ?? left
        queue.sync {
            let step = 1_000_000_000 / sampleRate
            for index in 0..<min(left.count, right.count) {
                let timestamp = SignalTime(nanoseconds: time.nanoseconds + UInt64(Double(index) * step))
                append(left: left[index], right: right[index], sampleRate: sampleRate, at: timestamp)
            }
        }
    }

    private func tick() {
        if drainBatch() > 0 { return }
        guard let lastFrame else { return }
        let now = SignalTime.now
        let idle = now.seconds - lastFrame.seconds
        guard idle >= 0.1,
              lastIdlePublication.map({ now.seconds - $0.seconds >= 0.004 }) ?? true else { return }
        // Leave room for an input device's buffer latency when capture resumes.
        let time = SignalTime(nanoseconds: now.nanoseconds - 60_000_000)
        var features = AudioFeatures()
        features.isSilent = idle > 2
        bus.publish(audio: SignalSample(features, at: time))
        if lastIdlePublication == nil {
            bus.publish(spectrum: SignalSample(AudioSpectrum(sampleRate: analyzer?.sampleRate ?? 48_000), at: time))
            if analyzer?.isBreakdown == true {
                bus.publish(event: SignalSample(SignalEvent(.breakdownEnd), at: time))
            }
        }
        lastIdlePublication = now
    }

    private func drainBatch() -> Int {
        let count = scratch.withUnsafeMutableBufferPointer { buffer.read(into: $0) }
        for index in 0..<count {
            let frame = scratch[index]
            append(left: frame.left, right: frame.right, sampleRate: frame.sampleRate,
                   at: SignalTime(nanoseconds: frame.nanoseconds))
        }
        return count
    }

    private func append(left: Float, right: Float, sampleRate: Double, at time: SignalTime) {
        let gap = lastFrame.map { time.seconds - $0.seconds } ?? 0
        if analyzer?.sampleRate != sampleRate || gap < -0.001 || gap > 0.012 {
            analyzer = FeatureAnalyzer(sampleRate: sampleRate, bus: bus)
        }
        lastFrame = time
        lastIdlePublication = nil
        analyzer?.append(left: left, right: right, at: time, settings: configuration)
    }
}

private final class FeatureAnalyzer {
    let sampleRate: Double
    private let bus: SignalBus
    private let spectral: SpectralAnalysis
    private var fast: FastAudioAnalysis
    private var structure = TrackStructure()
    private var features = AudioFeatures()
    private var sensitivity: Float = 1
    private var meters: [RollingRange]
    private var rmsRange: RollingRange
    private var peakRange: RollingRange
    private var agcDB: Float = 0
    private var appliedGain: Float = 1
    private var sub: Float = 0
    private var kick: Float = 0
    private var bpm = 120.0
    private var lastDecks: SignalSample<DeckState>?
    private var lastBassRelease: SignalTime?

    var isBreakdown: Bool { features.isBreakdown }

    init(sampleRate: Double, bus: SignalBus) {
        self.sampleRate = sampleRate
        self.bus = bus
        spectral = SpectralAnalysis(sampleRate: sampleRate)
        fast = FastAudioAnalysis(rate: sampleRate)
        meters = Array(repeating: RollingRange(capacity: Int(8 * sampleRate / 512)), count: 9)
        rmsRange = RollingRange(capacity: 3_000)
        peakRange = RollingRange(capacity: 3_000)
    }

    func append(left: Float, right: Float, at time: SignalTime, settings: AudioAnalysisSettings) {
        sensitivity = settings.sensitivity
        let left = left.isFinite ? min(8, max(-8, left)) : 0
        let right = right.isFinite ? min(8, max(-8, right)) : 0
        let hasSpectrum = spectral.append(left: left * appliedGain, right: right * appliedGain)
        let hop = fast.append(left: left, right: right, at: time)
        if let hop {
            updateLevels(hop, settings: settings)
            updateStructure(hop, settings: settings)
        }
        if hasSpectrum {
            updateBands(eq: settings.inputEQ, at: time)
        }
        if hop != nil {
            bus.publish(audio: SignalSample(settings.scaled(features), at: time))
        }
    }

    private func updateLevels(_ hop: AudioHop, settings: AudioAnalysisSettings) {
        features.rmsDBFS = amplitudeDB(hop.rms)
        features.peakDBFS = amplitudeDB(hop.peak)
        let level = hop.lufs + settings.inputGainDB
        if !settings.automaticGain {
            agcDB = 0
        } else if features.rmsDBFS >= -50 {
            let desired = min(18, max(-24, -18 - level))
            let timeConstant = desired > agcDB ? 4.0 : 0.45
            agcDB += Float(hop.seconds / timeConstant) * (desired - agcDB)
        }
        features.automaticGainDB = agcDB
        features.lufsShort = max(-120, level + agcDB)
        appliedGain = powf(10, (settings.inputGainDB + agcDB) / 20)
        let rmsDB = amplitudeDB(hop.rms * appliedGain)
        let peakDB = amplitudeDB(hop.peak * appliedGain)
        rmsRange.add(rmsDB)
        peakRange.add(peakDB)
        features.rms = rmsRange.normalize(rmsDB)
        features.peak = peakRange.normalize(peakDB)
        features.stereoCorrelation = hop.correlation
        features.stereoWidth = hop.width
        features.energy = features.rms
        sub += 0.24 * (hop.sub * appliedGain - sub)
        kick += 0.24 * (hop.kick * appliedGain - kick)

        publish(.kick, velocity: hop.kickVelocity, at: hop.timestamp)
        publish(.snare, velocity: hop.snareVelocity, at: hop.timestamp)
        publish(.hat, velocity: hop.hatVelocity, at: hop.timestamp)
    }

    private func updateBands(eq: ClosedRange<Double>, at time: SignalTime) {
        features.sub = normalized(0, sub)
        features.kick = normalized(1, kick)
        features.bass = normalized(2, spectral.band(60...250))
        features.lowMid = normalized(3, spectral.band(250...500))
        let body = spectral.band(150...250)
        let crack = spectral.band(1_500...5_000)
        features.snareBody = normalized(4, sqrt(body * body + crack * crack))
        features.vocal = normalized(5, spectral.band(200...4_000))
        features.presence = normalized(6, spectral.band(2_000...6_000))
        features.hatsAir = normalized(7, spectral.band(6_000...16_000))
        features.inputEQ = normalized(8, spectral.band(eq))
        (features.centroid, features.flatness, features.flux) = spectral.descriptors()
        bus.publish(spectrum: SignalSample(spectral.spectrum(), at: time))
    }

    private func normalized(_ index: Int, _ value: Float) -> Float {
        let db = amplitudeDB(value)
        meters[index].add(db)
        return meters[index].normalize(db)
    }

    private func updateStructure(_ hop: AudioHop, settings: AudioAnalysisSettings) {
        if let tempo = bus.latestTempo()?.value, (30...300).contains(tempo.bpm) { bpm = tempo.bpm }
        let result = structure.update(hop, bpm: bpm, buildBars: settings.buildBars,
                                      bassRelease: controllerReleasedBass(at: hop.timestamp))
        features.build = result.build
        features.isBreakdown = result.breakdown
        features.isSilent = result.silent
        if let kind = result.transition { publish(kind, velocity: 1, at: hop.timestamp) }
        if result.drop { publish(.drop, velocity: 1, at: hop.timestamp) }
    }

    private func controllerReleasedBass(at time: SignalTime) -> Bool {
        guard let sample = bus.latestDecks(), sample.timestamp != lastDecks?.timestamp,
              sample.timestamp <= time else { return false }
        defer { lastDecks = sample }
        guard let previous = lastDecks?.value, let deck = sample.value.liveDeck,
              lastBassRelease.map({ time.seconds - $0.seconds >= 0.5 }) ?? true else { return false }
        let current = deck == .a ? sample.value.a : sample.value.b
        let prior = deck == .a ? previous.a : previous.b
        let oldLive = deck == .a ? previous.b : previous.a
        let newOldLive = deck == .a ? sample.value.b : sample.value.a
        let released = prior.eqLow < 0.15 && current.eqLow > 0.25
        let swapped = previous.liveDeck != nil && previous.liveDeck != deck &&
            (oldLive.eqLow < 0.15 || newOldLive.eqLow < 0.15) && current.eqLow > 0.25
        guard current.isPlaying, released || swapped else { return false }
        lastBassRelease = time
        return true
    }

    private func publish(_ kind: SignalEvent.Kind, velocity: Float?, at time: SignalTime) {
        guard let velocity else { return }
        // Events still fire (tempo tracking needs every kick); only their strength follows sensitivity.
        bus.publish(event: SignalSample(SignalEvent(kind, strength: min(1, velocity * sensitivity)), at: time))
    }

}
