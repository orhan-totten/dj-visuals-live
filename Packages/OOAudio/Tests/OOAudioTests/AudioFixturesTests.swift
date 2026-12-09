import AVFoundation
import Foundation
import OOAudio
import OOCore
import Testing

private let fixtureRate = 48_000.0

/// Generate a PCM WAV and read it through the same float PCM interface as a simulator player.
private func fixtureWAV(seconds: Double, render: (Double) -> Float) throws -> [Float] {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: fixtureRate, channels: 1))
    let frames = AVAudioFrameCount(seconds * fixtureRate)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let output = try #require(buffer.floatChannelData?[0])
    for frame in 0..<Int(frames) { output[frame] = render(Double(frame) / fixtureRate) }

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
    let file = try AVAudioFile(forReading: url)
    try file.read(into: buffer)
    let pcm = try #require(buffer.floatChannelData?[0])
    return Array(UnsafeBufferPointer(start: pcm, count: Int(buffer.frameLength)))
}

private func time(_ seconds: Double) -> SignalTime {
    SignalTime(nanoseconds: UInt64((seconds * 1e9).rounded()))
}

private func burst(_ t: Double, onset: Double, hz: Double, amplitude: Double,
                   decay: Double, length: Double) -> Float {
    let age = t - onset
    guard (0..<length).contains(age) else { return 0 }
    return Float(amplitude * sin(2 * .pi * hz * age) * exp(-age / decay))
}

@Test func detectsWAVKickSnareAndHatOnsetsAndLimitsSnareRate() throws {
    let kicks = [0.101, 0.603, 1.102, 1.602, 2.100]
    let snares = [0.343, 0.448, 0.849, 1.348, 1.847, 2.345]
    let hats = [0.221, 0.721, 1.220, 1.720, 2.220]
    let samples = try fixtureWAV(seconds: 2.5) { t in
        let low = kicks.reduce(Float(0)) {
            $0 + burst(t, onset: $1, hz: 73, amplitude: 0.75, decay: 0.045, length: 0.155)
        }
        let mid = snares.reduce(Float(0)) {
            $0 + burst(t, onset: $1, hz: 2_700, amplitude: 0.48, decay: 0.027, length: 0.078)
                + burst(t, onset: $1, hz: 195, amplitude: 0.16, decay: 0.023, length: 0.078)
        }
        let high = hats.reduce(Float(0)) {
            $0 + burst(t, onset: $1, hz: 9_800, amplitude: 0.55, decay: 0.015, length: 0.045)
        }
        return low + mid + high
    }
    let bus = SignalBus()
    let buffer = PCMBuffer()
    let analysis = LiveAudioAnalysis(buffer: buffer, bus: bus)
    let kinds: [SignalEvent.Kind] = [.kick, .snare, .hat]
    var events: [SignalEvent.Kind: [Double]] = [:]
    var publishes = 0
    var lastPublication: SignalTime?
    samples.withUnsafeBufferPointer { pcm in
        for start in stride(from: 0, to: pcm.count, by: 128) {
            let block = UnsafeBufferPointer(rebasing: pcm[start..<min(pcm.count, start + 128)])
            buffer.write(left: block, sampleRate: fixtureRate, at: time(Double(start) / fixtureRate))
            analysis.drain()
            if let stamp = bus.snapshot().audio?.timestamp, stamp != lastPublication {
                publishes += 1
                lastPublication = stamp
            }
            for kind in kinds {
                if let event = bus.latestEvent(kind), events[kind]?.last != event.timestamp.seconds {
                    #expect((0...1).contains(event.value.strength))
                    events[kind, default: []].append(event.timestamp.seconds)
                }
            }
        }
    }
    #expect(publishes >= 500)
    let expected = [kicks, snares.filter { $0 != 0.448 }, hats]
    for (kind, expectedTimes) in zip(kinds, expected) {
        let actual = events[kind, default: []]
        #expect(actual.count == expectedTimes.count, "Unexpected \(kind) onsets \(actual)")
        for (measured, expectedTime) in zip(actual, expectedTimes) {
            #expect(abs(measured - expectedTime) <= 0.010)
        }
    }
}

@Test func sweepMovesSpectrumAndInputEQWithRawStereoMeters() throws {
    let samples = try fixtureWAV(seconds: 1) { t in
        Float(0.18 * sin(2 * .pi * (300 * t + 2_450 * t * t)))
    }
    let inverse = samples.map { -$0 }
    let bus = SignalBus()
    let analysis = LiveAudioAnalysis(buffer: PCMBuffer(), bus: bus,
                                     settings: AudioAnalysisSettings(inputEQ: 4_000...5_600))
    let earlyCount = Int(0.25 * fixtureRate)
    func analyze(_ range: Range<Int>) {
        samples.withUnsafeBufferPointer { left in
            inverse.withUnsafeBufferPointer { right in
                analysis.analyze(left: UnsafeBufferPointer(rebasing: left[range]),
                                 right: UnsafeBufferPointer(rebasing: right[range]),
                                 sampleRate: fixtureRate, at: time(Double(range.lowerBound) / fixtureRate))
            }
        }
    }
    analyze(0..<earlyCount)
    let early = try #require(bus.snapshot().audio).value
    analyze(earlyCount..<samples.count)
    let late = try #require(bus.snapshot().audio).value
    let spectrum = try #require(bus.latestSpectrum()).value
    #expect(late.inputEQ > early.inputEQ + 0.3)
    #expect(late.centroid > early.centroid + 0.1)
    #expect(late.flatness < 0.1)
    #expect(late.stereoCorrelation < -0.99)
    #expect(late.stereoWidth > 0.99)
    #expect(abs(late.rmsDBFS + 17.9) < 0.8)
    #expect(abs(late.peakDBFS + 14.9) < 0.5)
    #expect(spectrum.withLogBins { $0.count } == 32)
    let strongest = try #require(spectrum.withLinearBins { bins in
        bins.indices.max { bins[$0] < bins[$1] }
    })
    #expect(abs(Double(strongest) * fixtureRate / 1024 - 5_150) < 150)
    #expect(spectrum.withLinearBins { $0[strongest] } > 0.75)
}

@Test func structureFindsBuildBreakdownDropAndSilence() throws {
    let rate = 8_000.0
    let bus = SignalBus()
    let analysis = LiveAudioAnalysis(buffer: PCMBuffer(), bus: bus)
    var cursor = 0.0
    func feed(seconds: Double, _ signal: (Double) -> Float) {
        let samples = (0..<Int(rate * seconds)).map { signal(Double($0) / rate) }
        samples.withUnsafeBufferPointer { analysis.analyze(left: $0, sampleRate: rate, at: time(cursor)) }
        cursor += seconds
    }
    feed(seconds: 16.05) { t in
        Float(0.022 * exp(t / 7) * sin(2 * .pi * 45 * t))
    }
    #expect(try #require(bus.snapshot().audio).value.build > 0.5)
    feed(seconds: 8.2) { t in Float(0.09 * sin(2 * .pi * 1_000 * t)) }
    #expect(try #require(bus.snapshot().audio).value.isBreakdown)
    #expect(bus.latestEvent(.breakdownStart) != nil)
    let dropAt = cursor
    feed(seconds: 0.35) { t in
        burst(t, onset: 0.02, hz: 53, amplitude: 0.8, decay: 0.11, length: 0.25)
    }
    let drop = try #require(bus.latestEvent(.drop))
    #expect(abs(drop.timestamp.seconds - dropAt - 0.02) < 0.12)
    #expect(bus.latestEvent(.breakdownEnd) != nil)
    #expect(try #require(bus.snapshot().audio).value.isSilent == false)
    feed(seconds: 2.1) { _ in 0 }
    #expect(try #require(bus.snapshot().audio).value.isSilent)
}

@Test func gainUsesShortLoudnessWithSlowReleaseAndLeavesTheSourceMeterRaw() throws {
    let rate = 8_000.0
    let bus = SignalBus()
    let analysis = LiveAudioAnalysis(buffer: PCMBuffer(), bus: bus,
                                     settings: AudioAnalysisSettings(inputGainDB: 6, automaticGain: true))
    var cursor = 0.0
    func feed(seconds: Double, amplitude: Double) {
        let samples = (0..<Int(seconds * rate)).map {
            Float(amplitude * sin(2 * .pi * 1_000 * Double($0) / rate))
        }
        samples.withUnsafeBufferPointer { analysis.analyze(left: $0, sampleRate: rate, at: time(cursor)) }
        cursor += seconds
    }
    feed(seconds: 3.1, amplitude: 0.45)
    let loud = try #require(bus.snapshot().audio).value
    #expect(abs(loud.rmsDBFS + 9.95) < 0.6)
    #expect(abs(loud.lufsShort + 18) < 1)
    #expect(loud.automaticGainDB < -15)
    feed(seconds: 3.6, amplitude: 0.045)
    let early = try #require(bus.snapshot().audio).value
    feed(seconds: 8, amplitude: 0.045)
    let late = try #require(bus.snapshot().audio).value
    #expect(late.automaticGainDB > early.automaticGainDB + 4)
    #expect(abs(late.rmsDBFS + 29.95) < 0.6)
    #expect(abs(late.lufsShort + 18) < 2.5)
}
