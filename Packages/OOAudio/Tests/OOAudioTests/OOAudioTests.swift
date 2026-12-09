import OOAudio
import OOCore
import Testing

@Test func foundationContract() {
    let input = AudioInput(id: "tap", name: "Serato", kind: .processTap)
    #expect(input.kind == .processTap)
}

@Test func ringWrapsAndReportsOverflowWithStereoTimestamps() {
    let buffer = PCMBuffer(capacity: 4)
    var frames = Array(repeating: PCMBuffer.Frame(), count: 4)
    let origin = SignalTime(nanoseconds: 1_000_000)
    let input: [Float] = [1, 2, 3, 4, 5]
    let right: [Float] = [-1, -2, -3, -4, -5]
    let written = input.withUnsafeBufferPointer { left in
        right.withUnsafeBufferPointer {
            buffer.write(left: left, right: $0, sampleRate: 48_000, at: origin)
        }
    }
    #expect(written == 4)
    #expect(buffer.droppedFrames == 1)
    let read = frames.withUnsafeMutableBufferPointer {
        buffer.read(into: UnsafeMutableBufferPointer(rebasing: $0.prefix(2)))
    }
    #expect(read == 2)
    #expect(frames[1].left == 2 && frames[1].right == -2)
    #expect(frames[1].nanoseconds == 1_020_833)
    let nextTime = SignalTime(nanoseconds: 2_000_000)
    #expect([Float(6), 7].withUnsafeBufferPointer {
        buffer.write(left: $0, sampleRate: 44_100, at: nextTime)
    } == 2)
    #expect(frames.withUnsafeMutableBufferPointer { buffer.read(into: $0) } == 4)
    #expect(frames.map(\.left) == [3, 4, 6, 7])
    #expect(frames.map(\.right) == [-3, -4, 6, 7])
    #expect(frames[2].nanoseconds == nextTime.nanoseconds)
    #expect(frames[2].sampleRate == 44_100)
    #expect(frames.withUnsafeMutableBufferPointer { buffer.read(into: $0) } == 0)
}

@Test func captureProvidesSeratoSelectionAndWaitsForUnknownPID() throws {
    let capture = CoreAudioCapture()
    #expect(try capture.availableInputs().first == .serato)
    #expect(try capture.availableInputs().dropFirst().first == .systemAudio)
    try capture.start(processID: .max)
    #expect(capture.status == .waiting(.process(.max)))
    capture.stop()
    #expect(capture.status == .stopped)
}

@Test func sensitivityScalesWhatTheVisualsSee() {
    var features = AudioFeatures()
    features.kick = 0.9
    features.rms = 0.6
    features.hatsAir = 0.4
    features.isSilent = false
    let off = AudioAnalysisSettings(sensitivity: 0).scaled(features)
    #expect(off.kick == 0 && off.rms == 0 && off.hatsAir == 0)
    let quarter = AudioAnalysisSettings(sensitivity: 0.25).scaled(features)
    #expect(abs(quarter.kick - 0.225) < 0.0001)
    #expect(AudioAnalysisSettings().scaled(features) == features)
    #expect(AudioAnalysisSettings(sensitivity: 2).scaled(features).kick == 1, "clamped to 1")
    #expect(AudioAnalysisSettings(sensitivity: 9).sensitivity == 2)
}
