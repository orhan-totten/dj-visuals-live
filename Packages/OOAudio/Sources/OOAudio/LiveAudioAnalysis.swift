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
    /// Per-hop meters; offsets say how far under the mix each band sits when clearly present.
    private var mix: BandMeter
    private var peakMeter: BandMeter
    private var subMeter: BandMeter
    private var bassMeter: BandMeter
    private var lowMidMeter: BandMeter
    private var snareMeter: BandMeter
    private var vocalMeter: BandMeter
    private var presenceMeter: BandMeter
    private var hatsMeter: BandMeter
    /// The input EQ band comes from the spectrum, measured against the spectrum's full range.
    private var eqMeter: BandMeter
    private var spectrumMix: BandMeter
    /// Jumps on each detected kick and decays, so basslines do not hold the kick meter up.
    private var kickEnvelope: Float = 0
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
        let hops = 1 / fast.hopSeconds
        let frames = sampleRate / Double(SpectralAnalysis.hopSize)
        mix = BandMeter(rate: hops, mixOffset: 0)
        peakMeter = BandMeter(rate: hops, mixOffset: 3, releaseSeconds: 0.03)
        subMeter = BandMeter(rate: hops, mixOffset: -8)
        bassMeter = BandMeter(rate: hops, mixOffset: -4)
        lowMidMeter = BandMeter(rate: hops, mixOffset: -15)
        snareMeter = BandMeter(rate: hops, mixOffset: -15, releaseSeconds: 0.04)
        vocalMeter = BandMeter(rate: hops, mixOffset: -16, releaseSeconds: 0.1)
        presenceMeter = BandMeter(rate: hops, mixOffset: -21)
        hatsMeter = BandMeter(rate: hops, mixOffset: -27, releaseSeconds: 0.04)
        eqMeter = BandMeter(rate: frames, mixOffset: -12, attackSeconds: 0.01, releaseSeconds: 0.06)
        spectrumMix = BandMeter(rate: frames, mixOffset: 0, attackSeconds: 0.01, releaseSeconds: 0.06)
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
        let gain = appliedGain
        func feed(_ meter: inout BandMeter, _ amplitude: Float) { meter.add(amplitudeDB(amplitude * gain)) }
        feed(&mix, hop.rms)
        feed(&peakMeter, hop.peak)
        feed(&subMeter, hop.sub)
        feed(&bassMeter, hop.bass)
        feed(&lowMidMeter, hop.lowMid)
        feed(&snareMeter, hop.snare)
        feed(&vocalMeter, hop.vocal)
        feed(&presenceMeter, hop.presence)
        feed(&hatsMeter, hop.hats)
        let loud = mix.held
        features.rms = mix.value(mix: loud)
        features.peak = peakMeter.value(mix: loud)
        features.energy = features.rms
        features.sub = subMeter.value(mix: loud)
        features.bass = bassMeter.value(mix: loud)
        features.lowMid = lowMidMeter.value(mix: loud)
        features.snareBody = snareMeter.value(mix: loud)
        features.vocal = vocalMeter.value(mix: loud)
        features.presence = presenceMeter.value(mix: loud)
        features.hatsAir = hatsMeter.value(mix: loud)
        kickEnvelope *= exp(-Float(hop.seconds) / 0.12)
        if let velocity = hop.kickVelocity { kickEnvelope = max(kickEnvelope, 0.55 + 0.45 * velocity) }
        features.kick = kickEnvelope
        features.stereoCorrelation = hop.correlation
        features.stereoWidth = hop.width
        sub += 0.24 * (hop.sub * appliedGain - sub)
        kick += 0.24 * (hop.kick * appliedGain - kick)

        publish(.kick, velocity: hop.kickVelocity, at: hop.kickTime)
        publish(.snare, velocity: hop.snareVelocity, at: hop.snareTime)
        publish(.hat, velocity: hop.hatVelocity, at: hop.timestamp)
    }

    private func updateBands(eq: ClosedRange<Double>, at time: SignalTime) {
        spectrumMix.add(amplitudeDB(spectral.band(20...20_000)))
        eqMeter.add(amplitudeDB(spectral.band(eq)))
        // A narrow EQ band holds less of the mix: expect a share in proportion to its width in octaves.
        let octaves = max(0.1, min(10, Float(log2(max(eq.upperBound, 21) / max(eq.lowerBound, 20)))))
        let share = 10 * log10f(octaves / 10) - 3
        features.inputEQ = eqMeter.value(mix: spectrumMix.held - eqMeter.mixOffset + share)
        (features.centroid, features.flatness, features.flux) = spectral.descriptors()
        bus.publish(spectrum: SignalSample(spectral.spectrum(), at: time))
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
