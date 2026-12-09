import AVFoundation
import Foundation
import Metal
import Testing
@testable import OOAssets

@Test func clockLoopsAndRetriggers() {
    var clock = MediaPlaybackClock(duration: 2, speed: .beatSynced(bars: 4), retriggerCue: 0.25)
    let bpm = 124.0
    #expect(clock.advance(hostSeconds: 0, beat: 0, bpm: bpm) == 0)
    #expect(clock.advance(hostSeconds: 8 * 60 / bpm, beat: 8, bpm: bpm) == 1)
    #expect(clock.advance(hostSeconds: 16 * 60 / bpm, beat: 16, bpm: bpm) == 0)
    #expect(clock.advance(hostSeconds: 17 * 60 / bpm, beat: 17, bpm: bpm, retrigger: true) == 0.25)
    #expect(clock.advance(hostSeconds: 18 * 60 / bpm, beat: 18, bpm: bpm) == 0.375)

    var pingPong = MediaPlaybackClock(duration: 2, loopMode: .pingPong)
    #expect(pingPong.advance(hostSeconds: 0) == 0)
    #expect(pingPong.advance(hostSeconds: 2) == Double(2).nextDown)
    #expect(pingPong.advance(hostSeconds: 3) == 1)
    #expect(pingPong.advance(hostSeconds: 4) == 0)

    var hold = MediaPlaybackClock(duration: 1, loopMode: .playOnceHold, speed: .free(4))
    _ = hold.advance(hostSeconds: 0)
    #expect(hold.advance(hostSeconds: 30) == Double(1).nextDown)
    #expect(hold.advance(hostSeconds: 31) == Double(1).nextDown)
}

@Test func hapDecodesSnappyAndTwoPlaneAlpha() throws {
    let redBlock: [UInt8] = [0, 0xF8, 0, 0, 0, 0, 0, 0]
    let literal: [UInt8] = [8, 28] + redBlock
    let snappy = Data(section(0xBB, literal))
    let decoded = try HapFrame(bytes: snappy, width: 3, height: 2)
    #expect(decoded.rgbaBytes() == Data(Array(repeating: [UInt8(255), 0, 0, 255], count: 6).joined()))

    let color: [UInt8] = [128, 128, 0, 0, 0, 0, 0, 0, 0, 0x84, 0, 0, 0, 0, 0, 0]
    let alpha: [UInt8] = [64, 64, 0, 0, 0, 0, 0, 0]
    let twoPlane = Data(section(0x0D, section(0xAF, color) + section(0xA1, alpha)))
    let withAlpha = try HapFrame(bytes: twoPlane, width: 4, height: 4)
    #expect(withAlpha.alpha != nil)
    #expect(withAlpha.rgbaBytes()[3] == 64)

    let malformed = Data([0, 0, 0, 0xAB, 0xFF, 0xFF, 0xFF, 0xFF] + redBlock)
    #expect(throws: AssetError.self) { try HapFrame(bytes: malformed, width: 4, height: 4) }
}

@Test func generatedHapVideoImportsAndDecodesSamples() async throws {
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    for (file, codec, alpha) in [("Loop.mov", "Hap1", false), ("Alpha.mov", "Hap5", true),
                                 ("Quality.mov", "HapY", false)] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(file)", withExtension: nil))
        let asset = try await library.importAsset(at: url)
        #expect(asset.kind == .video)
        #expect(asset.metadata?.codec == codec)
        #expect(asset.metadata?.hasAlpha == alpha)
        #expect(asset.metadata?.width == 32)
        #expect(asset.metadata?.framesPerSecond == 24)
        let video = try await VideoSource.open(library.mediaURL(for: asset))
        let (reader, track) = try video.makeReader(at: 0)
        defer { reader.cancelReading() }
        let first = try #require(track.nextVideoSample())
        let decoded = try HapFrame(sample: first, width: video.width, height: video.height)
        let pixel = Array(decoded.rgbaBytes().prefix(4))
        #expect(pixel[0] > 235 && pixel[1] < 25 && pixel[2] < 25)
        #expect(alpha ? (110...145).contains(pixel[3]) : pixel[3] == 255)
    }
}

@Test func generatedMP4HasNativeTimingAndSamples() async throws {
    let url = try #require(Bundle.module.url(forResource: "Fixtures/Loop.mp4", withExtension: nil))
    let video = try await VideoSource.open(url)
    #expect(video.codec == "avc1")
    #expect(video.width == 32 && video.height == 32)
    #expect(video.frameRate == 24 && video.duration == 1)
    let reader = try AVAssetReader(asset: video.asset)
    let compressed = AVAssetReaderTrackOutput(track: video.track, outputSettings: nil)
    reader.add(compressed)
    try #require(reader.startReading())
    defer { reader.cancelReading() }
    #expect(compressed.nextVideoSample().flatMap(CMSampleBufferGetDataBuffer) != nil)
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device and native video decoder"))
func nativeAndHapPrerollAndLoopAtFourBars() async throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let folder = try fixtureFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = try ManagedAssetLibrary(root: folder.appending(path: "Library"))
    for file in ["Loop.mov", "Quality.mov", "Loop.mp4"] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(file)", withExtension: nil))
        let asset = try await library.importAsset(at: url)
        let player = try await MediaTexturePlayer.preroll(asset: asset, in: library, device: device)
        #expect(player.frame(at: 0)?.texture.width == 32)
        var clock = MediaPlaybackClock(duration: player.duration, speed: .beatSynced(bars: 4))
        _ = clock.advance(hostSeconds: 0, beat: 0, bpm: 124)
        let later = clock.advance(hostSeconds: 11 * 60 / 124, beat: 11, bpm: 124)
        _ = player.frame(at: later)
        for _ in 0..<100 {
            if player.frame(at: later)?.contains(later) == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(player.frame(at: later)?.contains(later) == true)
        let wrapped = clock.advance(hostSeconds: 16 * 60 / 124, beat: 16, bpm: 124)
        #expect(player.frame(at: wrapped)?.time == 0)
    }
}

private func section(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
    [UInt8(body.count & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8(body.count >> 16), type] + body
}
