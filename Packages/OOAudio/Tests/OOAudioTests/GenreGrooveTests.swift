import Foundation
import OOAudio
import OOCore
import Testing

// Synthetic grooves in the styles the app is mostly played with: rap/trap, afrobeats and R&B.
// Each knows where its hits are, so detection can be scored for missed and false hits.

private let rate = 48_000.0

private func stamp(_ seconds: Double) -> SignalTime {
    SignalTime(nanoseconds: UInt64((seconds * 1e9).rounded()))
}

final class Noise {
    var state: UInt64 = 0x2545F4914F6CDD1D
    func next() -> Float {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Float(Double(state % 2_000_001) / 1_000_000 - 1)
    }
}

/// Runs stereo audio through the analysis, collecting features and events.
func analyse(seconds: Double, _ render: (Double) -> (Float, Float))
    -> (frames: [(Double, AudioFeatures)], events: [SignalEvent.Kind: [Double]]) {
    let bus = SignalBus()
    let analysis = LiveAudioAnalysis(buffer: PCMBuffer(), bus: bus)
    var frames: [(Double, AudioFeatures)] = []
    var events: [SignalEvent.Kind: [Double]] = [:]
    var left = [Float](repeating: 0, count: 128), right = left
    let total = Int(seconds * rate)
    var start = 0
    while start < total {
        let n = min(128, total - start)
        for i in 0..<n { (left[i], right[i]) = render(Double(start + i) / rate) }
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                analysis.analyze(left: UnsafeBufferPointer(rebasing: l[0..<n]),
                                 right: UnsafeBufferPointer(rebasing: r[0..<n]),
                                 sampleRate: rate, at: stamp(Double(start) / rate))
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
    return (frames, events)
}

private func mean(_ frames: [(Double, AudioFeatures)], _ times: [Double], within: Double,
                  _ value: (AudioFeatures) -> Float) -> Float {
    let picked = frames.filter { f in times.contains { abs(f.0 - $0) <= within } }.map { value($0.1) }
    return picked.isEmpty ? 0 : picked.reduce(0, +) / Float(picked.count)
}

/// Fraction of expected hits found within `tolerance`, and the detections matching nothing.
func score(_ found: [Double], expected: [Double], tolerance: Double = 0.02)
    -> (recall: Double, extra: [Double]) {
    let hit = expected.filter { e in found.contains { abs($0 - e) <= tolerance } }
    let extra = found.filter { f in !expected.contains { abs(f - $0) <= tolerance } }
    return (expected.isEmpty ? 1 : Double(hit.count) / Double(expected.count), extra)
}

// MARK: Instruments

/// A kick with a pitch drop. `click` adds a beater transient; R&B kicks are rounder.
private func kick(_ age: Double, amplitude: Double = 0.8, click: Bool = true, start: Double = 160) -> Double {
    guard age >= 0 && age < 0.3 else { return 0 }
    let phase = 2 * .pi * (48 * age + (start - 48) * 0.025 * (1 - exp(-age / 0.025)))
    let body = sin(phase) * exp(-age / 0.11)
    let snap = click && age < 0.004 ? 0.35 * sin(2 * .pi * 3_200 * age) * (1 - age / 0.004) : 0
    return amplitude * (body + snap)
}

/// An 808: a pitched sine that starts a little sharp, sustains, and can glide to the next note.
private struct EightOhEight {
    struct Note { let start: Double; let length: Double; let hz: Double; let glideFrom: Double? }
    let notes: [Note]
    let amplitude: Double

    func sample(_ t: Double) -> Double {
        guard let note = notes.last(where: { $0.start <= t }), t < note.start + note.length else { return 0 }
        let age = t - note.start
        var hz = note.hz
        var phase: Double
        if let from = note.glideFrom {
            // Legato glide over 70 ms with no new attack.
            let g = min(1, age / 0.07)
            hz = from + (note.hz - from) * g
            phase = 2 * .pi * (from * age + (note.hz - from) * (age - 0.07 * (1 - exp(-age / 0.07))))
        } else {
            phase = 2 * .pi * (note.hz * age + note.hz * 0.6 * 0.02 * (1 - exp(-age / 0.02)))
        }
        _ = hz
        let attack = note.glideFrom == nil ? min(1, age / 0.002) : 1
        let release = min(1, (note.start + note.length - t) / 0.03)
        let sat = sin(phase) + 0.25 * sin(2 * phase)
        return amplitude * attack * release * sat
    }
}

/// A clap: noise band-passed around 1.4 kHz (as drum machines and most samples shape it), in three
/// quick bursts and a tail.
private struct Clap {
    // RBJ band-pass, 1.4 kHz, Q 0.9, at 48 kHz.
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    private static let coefficients: (b0: Double, b2: Double, a1: Double, a2: Double) = {
        let w = 2 * Double.pi * 1_400 / 48_000, alpha = sin(w) / (2 * 0.9), a0 = 1 + alpha
        return (alpha / a0, -alpha / a0, -2 * cos(w) / a0, (1 - alpha) / a0)
    }()
    mutating func sample(_ age: Double, _ noise: Noise) -> Double {
        guard age >= 0 && age < 0.12 else { return 0 }
        let c = Self.coefficients
        let x = Double(noise.next())
        let y = c.b0 * x + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        let bursts = age < 0.03 ? (age.truncatingRemainder(dividingBy: 0.01) < 0.004 ? 1.0 : 0.3) : 1.0
        return 1.6 * bursts * exp(-age / 0.035) * y
    }
}

/// High-passed noise: closed hats and shakers.
private struct Hat {
    var previous: Float = 0
    mutating func sample(_ age: Double, amplitude: Double, decay: Double, _ noise: Noise) -> Double {
        guard age >= 0 && age < decay * 5 else { previous = 0; return 0 }
        let n = noise.next()
        let high = n - previous
        previous = n
        return amplitude * exp(-age / decay) * Double(high)
    }
}

/// A centred voice: harmonics with vowel formants; `syllables` switches it on and off.
private func voice(_ t: Double, hz: Double, amplitude: Double) -> Double {
    var sum = 0.0
    let vibrato = 1 + 0.01 * sin(2 * .pi * 5.5 * t)
    for k in 1...16 {
        let f = hz * vibrato * Double(k)
        let formant = exp(-pow((f - 650) / 220, 2)) + 0.8 * exp(-pow((f - 1_150) / 260, 2))
            + 0.4 * exp(-pow((f - 2_600) / 400, 2)) + 0.05
        sum += formant * sin(2 * .pi * hz * Double(k) * t + Double(k * k))
    }
    return amplitude * sum
}

/// A wide pad: different detuned partials left and right.
private func pad(_ t: Double, amplitude: Double) -> (Double, Double) {
    var l = 0.0, r = 0.0
    for (i, f) in [261.6, 329.6, 392.0, 493.9].enumerated() {
        l += sin(2 * .pi * f * t + Double(i))
        r += sin(2 * .pi * f * 1.004 * t + Double(i) * 2.1)
    }
    return (amplitude * l, amplitude * r)
}

// MARK: Rap / trap

struct Groove {
    let name: String
    let seconds: Double
    let kicks: [Double]
    let render: (Double) -> (Float, Float)
}

func trapGroove() -> (Groove, claps: [Double], hats: [Double], rapStart: Double) {
    // 140 BPM written as half-time: a bar is 4 beats of 60/140 s.
    let beat = 60.0 / 140, sixteenth = beat / 4, bar = 4 * beat
    let bars = 8
    // Kick/808 hits in sixteenths within a bar (trap-style syncopation).
    let pattern = [0, 6, 10, 11]
    var kickTimes: [Double] = []
    var notes: [EightOhEight.Note] = []
    let pitches = [43.65, 43.65, 51.9, 38.9]
    for b in 0..<bars {
        for (i, step) in pattern.enumerated() {
            let t = Double(b) * bar + Double(step) * sixteenth
            kickTimes.append(t)
            let next = i + 1 < pattern.count ? Double(pattern[i + 1]) * sixteenth : 16 * sixteenth
            let length = next - Double(step) * sixteenth
            notes.append(.init(start: t, length: length * 0.55, hz: pitches[i], glideFrom: nil))
            // Half the notes slide up to a new pitch while still held: no new hit.
            if i == 0 {
                notes.append(.init(start: t + length * 0.55, length: length * 0.45, hz: 58.3, glideFrom: pitches[i]))
            } else {
                notes[notes.count - 1] = .init(start: t, length: length, hz: pitches[i], glideFrom: nil)
            }
        }
    }
    let eight = EightOhEight(notes: notes.sorted { $0.start < $1.start }, amplitude: 0.55)
    // Clap on beat 3 of each bar (half-time backbeat).
    let claps = (0..<bars).map { Double($0) * bar + 2 * beat }
    // Hats on eighths, with a 1/32 roll in the last beat of every other bar.
    var hats: [Double] = []
    for b in 0..<bars {
        for e in 0..<6 { hats.append(Double(b) * bar + Double(e) * beat / 2) }
        if b % 2 == 1 {
            for r in 0..<8 { hats.append(Double(b) * bar + 3 * beat + Double(r) * beat / 8) }
        } else {
            hats.append(Double(b) * bar + 3 * beat); hats.append(Double(b) * bar + 3.5 * beat)
        }
    }
    // A rapper: short syllables in bars 4–8.
    let rapStart = 4 * bar
    let noise = Noise()
    var hat = Hat()
    var clapper = Clap()
    let groove = Groove(name: "trap", seconds: Double(bars) * bar, kicks: kickTimes) { t in
        var s = eight.sample(t)
        if let k = kickTimes.last(where: { $0 <= t }) { s += kick(t - k, amplitude: 0.6) }
        if let c = claps.last(where: { $0 <= t }) { s += clapper.sample(t - c, noise) }
        if let h = hats.last(where: { $0 <= t }) { s += hat.sample(t - h, amplitude: 0.18, decay: 0.012, noise) }
        var v = 0.0
        if t >= rapStart {
            let syllable = (t - rapStart).truncatingRemainder(dividingBy: sixteenth * 2)
            if syllable < sixteenth * 1.5 { v = voice(t, hz: 150, amplitude: 0.05) * min(1, syllable / 0.01) }
        }
        let (pl, pr) = pad(t, amplitude: 0.015)
        return (Float(s + v + pl), Float(s + v + pr))
    }
    return (groove, claps, hats, rapStart)
}

@Test func trapKicksAnd808sAreFoundWithoutGlidesOrRollsTriggeringKicks() {
    let (groove, claps, hats, rapStart) = trapGroove()
    let kickTimes = groove.kicks
    let (frames, events) = analyse(seconds: groove.seconds, groove.render)

    let kicks = score(events[.kick, default: []].filter { $0 > 1 }, expected: kickTimes.filter { $0 > 1 })
    #expect(kicks.recall >= 0.9, "kick recall \(kicks.recall)")
    #expect(kicks.extra.count <= 2, "extra kicks \(kicks.extra)")
    let snares = score(events[.snare, default: []].filter { $0 > 1 }, expected: claps.filter { $0 > 1 }, tolerance: 0.03)
    #expect(snares.recall >= 0.85, "clap recall \(snares.recall)")
    #expect(snares.extra.count <= 2, "extra claps \(snares.extra)")
    let hatScore = score(events[.hat, default: []].filter { $0 > 1 }, expected: hats.filter { $0 > 1 })
    #expect(hatScore.recall >= 0.7, "hat recall \(hatScore.recall)")
    let instrumental = frames.filter { $0.0 > 1.5 && $0.0 < rapStart }.map(\.1.vocal)
    let rapping = frames.filter { $0.0 > rapStart + 0.5 }.map(\.1.vocal)
    let quiet = instrumental.reduce(0, +) / Float(max(1, instrumental.count))
    let loud = rapping.reduce(0, +) / Float(max(1, rapping.count))
    #expect(loud > quiet + 0.25, "vocal: beat only \(quiet), with rap \(loud)")
    // The kick meter jumps on every hit: the 30 ms after each one reads high.
    let kickMeter = mean(frames, kickTimes.filter { $0 > 1 }.map { $0 + 0.015 }, within: 0.015) { $0.kick }
    #expect(kickMeter > 0.5, "kick meter after hits \(kickMeter)")
}

// MARK: Afrobeats

func afroGroove() -> (Groove, rims: [Double], bassNotes: [(Double, Double)], bar: Double) {
    let beat = 60.0 / 106, sixteenth = beat / 4, bar = 4 * beat
    let bars = 8
    // Kick on 1 and the "and of 2" plus 4 (a common afrobeats pattern), in sixteenths.
    let kickSteps = [0, 6, 12]
    let kickTimes = (0..<bars).flatMap { b in kickSteps.map { Double(b) * bar + Double($0) * sixteenth } }
    // Round bass notes, 20 ms attack, mostly between the kicks.
    let bassSteps = [(3, 55.0), (8, 61.7), (10, 55.0), (14, 49.0)]
    let bassNotes = (0..<bars).flatMap { b in bassSteps.map { (Double(b) * bar + Double($0.0) * sixteenth, $0.1) } }
    let rims = (0..<bars).flatMap { b in [1.0, 3.0].map { Double(b) * bar + $0 * beat } }
    let shakers = (0..<bars * 16).map { Double($0) * sixteenth }
    let noise = Noise()
    var shaker = Hat()
    let groove = Groove(name: "afrobeats", seconds: Double(bars) * bar, kicks: kickTimes) { t in
        var s = 0.0
        if let k = kickTimes.last(where: { $0 <= t }) { s += kick(t - k, amplitude: 0.75) }
        if let (start, hz) = bassNotes.last(where: { $0.0 <= t }) {
            let age = t - start
            if age < 0.3 { s += 0.32 * min(1, age / 0.02) * exp(-age / 0.25) * sin(2 * .pi * hz * age) }
        }
        if let r = rims.last(where: { $0 <= t }) {
            let age = t - r
            if age < 0.05 { s += 0.4 * exp(-age / 0.012) * (sin(2 * .pi * 1_700 * age) + 0.6 * Double(noise.next())) }
        }
        if let k = shakers.last(where: { $0 <= t }) { s += shaker.sample(t - k, amplitude: 0.07, decay: 0.03, noise) }
        let sung = t > 4 * bar ? voice(t, hz: 220, amplitude: 0.035) : 0
        let (pl, pr) = pad(t, amplitude: 0.02)
        return (Float(s + sung + pl), Float(s + sung + pr))
    }
    return (groove, rims, bassNotes, bar)
}

@Test func afrobeatsSyncopatedKicksAreFoundAndTheRoundBassDoesNotFireKicks() {
    let (groove, rims, bassNotes, bar) = afroGroove()
    let kickTimes = groove.kicks
    let (frames, events) = analyse(seconds: groove.seconds, groove.render)
    let kicks = score(events[.kick, default: []].filter { $0 > 1 }, expected: kickTimes.filter { $0 > 1 })
    #expect(kicks.recall >= 0.9, "kick recall \(kicks.recall)")
    #expect(kicks.extra.count <= 2, "extra kicks \(kicks.extra)")
    let snares = score(events[.snare, default: []].filter { $0 > 1 }, expected: rims.filter { $0 > 1 }, tolerance: 0.03)
    #expect(snares.recall >= 0.8, "rim recall \(snares.recall)")
    let bassMeter = mean(frames, bassNotes.filter { $0.0 > 1 }.map { $0.0 + 0.06 }, within: 0.03) { $0.bass }
    #expect(bassMeter > 0.45, "bass meter on bass notes \(bassMeter)")
    let before = frames.filter { $0.0 > 2 && $0.0 < 4 * bar }.map(\.1.vocal)
    let after = frames.filter { $0.0 > 4 * bar + 0.5 }.map(\.1.vocal)
    let a = before.reduce(0, +) / Float(max(1, before.count)), b = after.reduce(0, +) / Float(max(1, after.count))
    #expect(b > a + 0.3, "vocal before \(a) after \(b)")
}

// MARK: R&B

func rnbGroove() -> Groove {
    let beat = 60.0 / 88, sixteenth = beat / 4, bar = 4 * beat
    let bars = 6
    let kickSteps = [0, 7, 10]
    let kickTimes = (0..<bars).flatMap { b in kickSteps.map { Double(b) * bar + Double($0) * sixteenth } }
    let snaps = (0..<bars).flatMap { b in [1.0, 3.0].map { Double(b) * bar + $0 * beat } }
    // A sustained sub that changes note every half bar with no gap.
    let subNotes = [41.2, 41.2, 46.2, 36.7]
    let noise = Noise()
    return Groove(name: "R&B", seconds: Double(bars) * bar, kicks: kickTimes) { t in
        var s = 0.0
        if let k = kickTimes.last(where: { $0 <= t }) { s += kick(t - k, amplitude: 0.55, click: false, start: 110) }
        let hz = subNotes[Int(t / (bar / 2)) % subNotes.count]
        s += 0.3 * sin(2 * .pi * hz * t)
        if let c = snaps.last(where: { $0 <= t }) {
            let age = t - c
            if age < 0.04 { s += 0.3 * exp(-age / 0.008) * Double(noise.next()) }
        }
        let singer = voice(t, hz: 247, amplitude: 0.03 * (0.6 + 0.4 * sin(2 * .pi * t / bar)))
        let (pl, pr) = pad(t, amplitude: 0.03)
        return (Float(s + singer + pl), Float(s + singer + pr))
    }
}

@Test func rnbRoundKicksOverASustainedSubAreFound() {
    let groove = rnbGroove()
    let kickTimes = groove.kicks
    let (frames, events) = analyse(seconds: groove.seconds, groove.render)
    let kicks = score(events[.kick, default: []].filter { $0 > 1 }, expected: kickTimes.filter { $0 > 1 })
    #expect(kicks.recall >= 0.85, "kick recall \(kicks.recall)")
    #expect(kicks.extra.count <= 2, "extra kicks \(kicks.extra)")
    let vocal = frames.filter { $0.0 > 2 }.map(\.1.vocal)
    let average = vocal.reduce(0, +) / Float(max(1, vocal.count))
    #expect(average > 0.4, "vocal while singing \(average)")
    let sub = frames.filter { $0.0 > 2 }.map(\.1.sub)
    #expect(sub.reduce(0, +) / Float(max(1, sub.count)) > 0.4)
}
