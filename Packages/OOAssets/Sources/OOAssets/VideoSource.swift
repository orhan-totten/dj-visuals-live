import AVFoundation
import CoreGraphics
import Foundation

struct VideoSource {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let range: CMTimeRange
    let transform: CGAffineTransform
    let width: Int
    let height: Int
    let frameRate: Double
    let codec: String
    let hasAlpha: Bool

    var duration: Double { range.duration.seconds }
    var isHap: Bool { Self.hapCodecs.contains(codec) }

    static let extensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mpeg", "mpg", "mts"]
    private static let hapCodecs: Set<String> = ["Hap1", "Hap5", "HapY", "HapM", "HapA", "Hap7", "HapH"]

    static func open(_ url: URL) async throws -> Self {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else {
            throw AssetError.unsupportedVideoCodec(url.pathExtension.uppercased())
        }
        let (rate, range, transform) = try await track.load(.nominalFrameRate, .timeRange, .preferredTransform)
        let duration = range.duration.seconds
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard duration.isFinite, duration > 0, dimensions.width > 0, dimensions.height > 0 else {
            throw AssetError.invalidMedia("Invalid video duration or dimensions.")
        }
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        let codec = String(decoding: withUnsafeBytes(of: subtype.bigEndian, Array.init), as: UTF8.self)
        let declaredAlpha = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel)
        let hasAlpha = (declaredAlpha as? Bool) == true || ["Hap5", "HapM", "HapA", "Hap7", "ap4h", "ap4x", "muxa"].contains(codec)
        return Self(asset: asset, track: track, range: range, transform: transform,
                    width: Int(dimensions.width), height: Int(dimensions.height),
                    frameRate: rate.isFinite && rate > 0 ? Double(rate) : 30,
                    codec: codec, hasAlpha: hasAlpha)
    }

    func preview() async throws -> AssetPreview {
        let image: CGImage
        if isHap {
            let (reader, output) = try makeReader(at: 0)
            defer { reader.cancelReading() }
            guard let sample = output.nextVideoSample() else {
                throw AssetError.invalidMedia("HAP video has no readable frames.")
            }
            image = try HapFrame(sample: sample, width: width, height: height).image()
        } else {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 512, height: 512)
            do {
                image = try await generator.image(at: range.start).image
            } catch {
                try Task.checkCancellation()
                throw AssetError.unsupportedVideoCodec(codec)
            }
        }
        let size = CGRect(x: 0, y: 0, width: width, height: height).applying(transform).size
        return try AssetPreview(image: image, metadata: AssetMetadata(
            width: Int(size.width.rounded()), height: Int(size.height.rounded()),
            duration: duration, framesPerSecond: frameRate, hasAlpha: hasAlpha, codec: codec
        ))
    }

    func makeReader(at seconds: Double) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: isHap ? nil : [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AssetError.unsupportedVideoCodec(codec) }
        reader.add(output)
        let offset = CMTime(seconds: seconds, preferredTimescale: 60000)
        reader.timeRange = CMTimeRange(start: range.start + offset, end: range.end)
        guard reader.startReading() else { throw AssetError.unsupportedVideoCodec(codec) }
        return (reader, output)
    }
}

public enum AssetTranscoder {
    /// AVFoundation conversion for codecs macOS can read. The caller supplies a new output URL.
    public static func toProRes(_ source: URL, output: URL) async throws {
        guard source.isFileURL, output.isFileURL, !FileManager.default.fileExists(atPath: output.path) else {
            throw AssetError.invalidMedia("Conversion requires local media and a new output URL.")
        }
        let input = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: input, presetName: AVAssetExportPresetAppleProRes4444LPCM),
              session.supportedFileTypes.contains(.mov) else {
            throw AssetError.unsupportedVideoCodec(source.pathExtension)
        }
        let staged = output.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: staged) }
        if #available(macOS 15, *) {
            try await session.export(to: staged, as: .mov)
        } else {
            try await exportOnSonoma(session, to: staged)
        }
        try FileManager.default.moveItem(at: staged, to: output)
    }

    @available(macOS, introduced: 14.2, obsoleted: 15)
    private static func exportOnSonoma(_ session: AVAssetExportSession, to url: URL) async throws {
        session.outputURL = url
        session.outputFileType = .mov
        await session.export()
        guard session.status == .completed else {
            throw session.error ?? AssetError.invalidMedia("Video conversion failed.")
        }
    }
}

extension AVAssetReaderTrackOutput {
    func nextVideoSample() -> CMSampleBuffer? {
        // A QuickTime edit boundary is delivered as a zero-sample buffer.
        while let sample = copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { return sample }
        }
        return nil
    }
}
