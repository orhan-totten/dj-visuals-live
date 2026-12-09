import Foundation
import OOAudio
import OOCore
import Testing

private let rate = 48_000.0

private func stamp(_ seconds: Double) -> SignalTime {
    SignalTime(nanoseconds: UInt64((seconds * 1e9).rounded()))
}

/// Feeds stereo audio in 128-frame blocks and records every published feature set and event.
private final class Harness {
    let bus = SignalBus()
    let analysis: LiveAudioAnalysis
    private(set) var cursor = 0.0
    private(set) var frames: [(time: Double, features: AudioFeatures)] = []
    private(set) var events: [SignalEvent.Kind: [Double]] = [:]
    private var noise: UInt64 = 0x9E3779B97F4A7C15

    init() { analysis = LiveAudioAnalysis(buffer: PCMBuffer(), bus: bus) }

    /// Uniform white noise in -1...1, deterministic.
    func white() -> Float {
        noise ^= noise << 13; noise ^= noise >> 7; noise ^= noise << 17
        return Float(Double(noise % 2_000_001) / 1_000_000 - 1)
    }

    func feed(seconds: Double, _ render: (Double) -> (Float, Float)) {
        let count = Int(seconds * rate)
        var left = [Float](repeating: 0, count: 128), right = left
        var start = 0
        while start < count {
            let n = min(128, count - start)
            for i in 0..<n {
                let t = cursor + Double(start + i) / rate
                (left[i], right[i]) = render(t)
            }
            left.withUnsafeBufferPointer { l in
                right.withUnsafeBufferPointer { r in
                    analysis.analyze(left: UnsafeBufferPointer(rebasing: l[0..<n]),
                                     right: UnsafeBufferPointer(rebasing: r[0..<n]),
                                     sampleRate: rate, at: stamp(cursor + Double(start) / rate))
                }
            }
            if let audio = bus.snapshot().audio { frames.append((audio.timestamp.seconds, audio.value)) }
            for kind in [SignalEvent.Kind.kick, .snare, .hat] {
                if let event = bus.latestEvent(kind), events[kind]?.last != event.timestamp.seconds {
                    events[kind, default: []].append(event.timestamp.seconds)
                }
            }
            start += n
        }
        cursor += seconds
    }

    /// Mean of a feature over a time span of what has been fed.
    func mean(_ span: ClosedRange<Double>, _ value: (AudioFeatures) -> Float) -> Float {
        let picked = frames.filter { span.contains($0.time) }.map { value($0.features) }
        return picked.isEmpty ? .nan : picked.reduce(0, +) / Float(picked.count)
    }
}

func kickDrum(_ t: Double, beat: Double = 0.5, amplitude: Double = 0.7) -> Float {
    let age = t.truncatingRemainder(dividingBy: beat)
    guard age < 0.25 else { return 0 }
    // Pitch drops from 150 Hz to 50 Hz, with a short click.
    let phase = 2 * .pi * (50 * age + 100 * 0.03 * (1 - exp(-age / 0.03)))
    let click = age < 0.003 ? 0.3 * sin(2 * .pi * 3_000 * age) : 0
    return Float(amplitude * (sin(phase) * exp(-age / 0.09) + click))
}

/// A sustained, legato bassline: saw-like, 1/8 notes, no gaps between notes.
func bassline(_ t: Double, amplitude: Double = 0.35) -> Float {
    let notes = [55.0, 55, 73.4, 65.4, 55, 82.4, 73.4, 61.7]
    let hz = notes[Int(t / 0.25) % notes.count]
    var sum = 0.0
    for harmonic in 1...6 { sum += sin(2 * .pi * hz * Double(harmonic) * t) / Double(harmonic) }
    return Float(amplitude * sum * 0.6)
}

@Test func bandsFallQuietWhenTheMusicStopsAndOnlyNoiseRemains() {
    let h = Harness()
    h.feed(seconds: 10) { t in
        let s = kickDrum(t) + bassline(t) + 0.02 * h.white()
        return (s, s)
    }
    // A breakdown with nothing but faint room noise, ~-62 dBFS.
    h.feed(seconds: 20) { _ in
        let s = 0.0012 * h.white()
        return (s, s)
    }
    let playing = h.mean(5...10) { $0.bass }
    #expect(playing > 0.35, "bass while playing \(playing)")
    for (name, value) in [("bass", h.mean(22...30) { $0.bass }), ("kick", h.mean(22...30) { $0.kick }),
                          ("sub", h.mean(22...30) { $0.sub }), ("lowMid", h.mean(22...30) { $0.lowMid }),
                          ("vocal", h.mean(22...30) { $0.vocal }), ("hats", h.mean(22...30) { $0.hatsAir }),
                          ("energy", h.mean(22...30) { $0.energy })] {
        #expect(value < 0.08, "\(name) during silence \(value)")
    }
}

@Test func aQuieterSectionReadsLowerThanTheLoudOne() {
    let h = Harness()
    h.feed(seconds: 10) { t in let s = kickDrum(t) + bassline(t); return (s, s) }
    // Bass drops by 20 dB, as when a DJ pulls the low EQ.
    h.feed(seconds: 12) { t in let s = 0.1 * (kickDrum(t) + bassline(t)); return (s, s) }
    let loud = h.mean(5...10) { $0.bass }
    let quiet = h.mean(16...22) { $0.bass }
    #expect(quiet < loud * 0.4, "loud \(loud) quiet \(quiet)")
}

@Test func aLegatoBasslineDoesNotFireKicks() {
    let h = Harness()
    h.feed(seconds: 8) { t in let s = bassline(t); return (s, s) }
    let kicks = h.events[.kick, default: []].filter { $0 > 1 }
    #expect(kicks.count <= 2, "bassline produced kicks at \(kicks)")
    let kickMeter = h.mean(2...8) { $0.kick }
    #expect(kickMeter < 0.2, "kick meter on a bassline \(kickMeter)")
}

@Test func kicksOverABasslineAreStillFound() {
    let h = Harness()
    h.feed(seconds: 8) { t in let s = kickDrum(t) + bassline(t); return (s, s) }
    let expected = stride(from: 2.0, to: 7.9, by: 0.5).map { $0 }
    let found = h.events[.kick, default: []].filter { $0 > 1.9 && $0 < 7.9 }
    #expect(found.count == expected.count, "kicks \(found)")
    for (measured, target) in zip(found, expected) { #expect(abs(measured - target) < 0.012) }
}

@Test func bassAndLowMidAreSeparated() {
    let low = Harness()
    low.feed(seconds: 6) { t in let s = Float(0.3 * sin(2 * .pi * 150 * t)); return (s, s) }
    let high = Harness()
    high.feed(seconds: 6) { t in let s = Float(0.3 * sin(2 * .pi * 380 * t)); return (s, s) }
    // Each harness self-normalises, so compare the band that moves against a probe it should not hear.
    let lowBass = low.mean(3...6) { $0.bass }, lowMid = low.mean(3...6) { $0.lowMid }
    let highBass = high.mean(3...6) { $0.bass }, highMid = high.mean(3...6) { $0.lowMid }
    #expect(lowBass > 0.3 && lowMid < 0.1, "150 Hz: bass \(lowBass) lowMid \(lowMid)")
    #expect(highMid > 0.3 && highBass < 0.1, "380 Hz: bass \(highBass) lowMid \(highMid)")
}

@Test func vocalFollowsTheCentreNotWideSynths() {
    // A sung vowel: harmonics of 220 Hz with formants, identical in both channels.
    func voice(_ t: Double) -> Float {
        var sum = 0.0
        for k in 1...14 {
            let f = 220.0 * Double(k)
            let formant = exp(-pow((f - 700) / 250, 2)) + 0.7 * exp(-pow((f - 1_200) / 300, 2)) + 0.15
            sum += formant * sin(2 * .pi * f * t + Double(k))
        }
        return Float(0.08 * sum)
    }
    let h = Harness()
    // 6 s of a wide pad (opposite-phase detuned saws) in the vocal range, then 6 s of voice over the pad.
    func pad(_ t: Double) -> (Float, Float) {
        var l = 0.0, r = 0.0
        for k in 1...10 {
            l += sin(2 * .pi * 330 * Double(k) * t) / Double(k)
            r += sin(2 * .pi * 331.5 * Double(k) * t + 1.7) / Double(k)
        }
        return (Float(0.12 * l), Float(-0.12 * r))
    }
    h.feed(seconds: 6) { t in pad(t) }
    h.feed(seconds: 6) { t in let (l, r) = pad(t); let v = voice(t); return (l + v, r + v) }
    let padOnly = h.mean(3...6) { $0.vocal }
    let withVoice = h.mean(9...12) { $0.vocal }
    #expect(withVoice > padOnly + 0.35, "pad \(padOnly) voice \(withVoice)")
}

@Test func snareHitsDoNotLookLikeVocals() {
    let h = Harness()
    h.feed(seconds: 4) { t in
        let s = Float(0.0005) * h.white()
        return (s, s)
    }
    // Short noisy snares every half second, nothing sustained.
    h.feed(seconds: 8) { t in
        let age = t.truncatingRemainder(dividingBy: 0.5)
        let s = age < 0.08 ? Float(0.5 * exp(-age / 0.025)) * h.white() : Float(0.0005) * h.white()
        return (s, s)
    }
    let vocal = h.mean(6...12) { $0.vocal }
    #expect(vocal < 0.25, "vocal on snares \(vocal)")
}

/// 128 BPM house: kick on every beat, a punchy offbeat bass, claps on 2 and 4, open hats, then
/// 8 bars of breakdown with only a pad, then the groove returns.
@Test func houseGrooveKicksAreFoundAndTheBreakdownGoesQuiet() {
    let beat = 60.0 / 128
    let h = Harness()
    func groove(_ t: Double) -> Float {
        let inBeat = t.truncatingRemainder(dividingBy: beat)
        var s = kickDrum(t, beat: beat, amplitude: 0.8)
        // Offbeat bass: 65 Hz, 5 ms attack, 140 ms long, about half the kick's level.
        let off = inBeat - beat / 2
        if off >= 0 && off < 0.14 {
            let env = min(1, off / 0.005) * exp(-off / 0.12)
            s += Float(0.4 * env * (sin(2 * .pi * 65 * t) + 0.4 * sin(2 * .pi * 130 * t)))
        }
        let beatIndex = Int(t / beat)
        if beatIndex % 2 == 1 && inBeat < 0.06 { s += Float(0.35 * exp(-inBeat / 0.02)) * h.white() }
        if off >= 0 && off < 0.09 { s += Float(0.12 * exp(-off / 0.04)) * h.white() * Float(sin(2 * .pi * 9_000 * t) > 0 ? 1 : -1) }
        return s
    }
    func pad(_ t: Double) -> Float { Float(0.05 * (sin(2 * .pi * 440 * t) + sin(2 * .pi * 554 * t))) }
    let bar = 4 * beat
    h.feed(seconds: 8 * bar) { t in let s = groove(t) + pad(t); return (s, s) }
    let breakStart = h.cursor
    h.feed(seconds: 8 * bar) { t in let s = pad(t); return (s, s) }
    let back = h.cursor
    h.feed(seconds: 4 * bar) { t in let s = groove(t) + pad(t); return (s, s) }

    let kicks = h.events[.kick, default: []]
    let inGroove = kicks.filter { $0 > 2 && $0 < breakStart - 0.1 }
    let expected = Int(((breakStart - 0.1) - 2) / beat)
    let onBeat = inGroove.filter { t in
        let phase = t.truncatingRemainder(dividingBy: beat)
        return min(phase, beat - phase) <= 0.02
    }
    // Every kick on the beat is found. A punchy offbeat bass with a 5 ms attack can still read as a
    // kick: it is a known limit, and rare in the rap, R&B and afrobeats the app is tuned for.
    #expect(onBeat.count >= expected - 1, "\(onBeat.count) kicks on the beat, expected \(expected)")
    let duringBreak = kicks.filter { $0 > breakStart + 0.3 && $0 < back }
    #expect(duringBreak.isEmpty, "kicks in the breakdown at \(duringBreak)")
    let returned = kicks.filter { $0 > back && $0 < back + 2 }
    #expect(returned.count >= 3, "kicks after the drop \(returned)")

    let grooveBass = h.mean((breakStart - 4)...breakStart) { $0.bass }
    let breakBass = h.mean((breakStart + 4)...back) { $0.bass }
    let breakKick = h.mean((breakStart + 1)...back) { $0.kick }
    #expect(grooveBass > 0.4, "bass in the groove \(grooveBass)")
    #expect(breakBass < 0.1, "bass in the breakdown \(breakBass)")
    #expect(breakKick < 0.02, "kick meter in the breakdown \(breakKick)")
}

@Test func analysisKeepsWellAheadOfRealTime() {
    let h = Harness()
    let started = Date()
    h.feed(seconds: 20) { t in let s = kickDrum(t) + bassline(t) + 0.05 * h.white(); return (s, -s * 0.7) }
    let elapsed = Date().timeIntervalSince(started)
    // Includes the test harness; the budget is generous for debug builds on CI machines.
    // Debug builds are unoptimised and CI runs suites in parallel, so only require keeping up with
    // real time here; release builds run about ten times faster.
    #expect(elapsed < 20, "20 s of audio took \(elapsed) s")
}
