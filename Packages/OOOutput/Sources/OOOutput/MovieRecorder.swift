import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import Metal
import OOCore

public struct RecordingOptions: Codable, Equatable, Sendable {
    public enum Codec: String, Codable, CaseIterable, Sendable {
        case hevc, proRes422
        public var label: String { self == .hevc ? "HEVC" : "ProRes 422" }
        fileprivate var videoCodec: AVVideoCodecType { self == .hevc ? .hevc : .proRes422 }
    }

    public enum Aspect: String, Codable, CaseIterable, Sendable {
        case landscape, portrait, square
        public var label: String {
            switch self {
            case .landscape: "16:9"
            case .portrait: "9:16"
            case .square: "1:1"
            }
        }
        fileprivate var units: (width: Int, height: Int) {
            switch self {
            case .landscape: (16, 9)
            case .portrait: (9, 16)
            case .square: (1, 1)
            }
        }

        public func dimensions(fitting source: CGSize) -> CGSize {
            let ratio = units
            let scale = max(2, Int(min(source.width / CGFloat(ratio.width),
                                      source.height / CGFloat(ratio.height))) / 2 * 2)
            return CGSize(width: ratio.width * scale, height: ratio.height * scale)
        }
    }

    public var codec: Codec = .hevc
    public var aspect: Aspect = .landscape

    public init() {}
}

public enum RecordingError: LocalizedError {
    case alreadyRecording, unsupportedConfiguration, noFrames, writeFailed

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording: "A recording is already active."
        case .unsupportedConfiguration: "The encoder could not accept the selected recording settings."
        case .noFrames: "No video frames reached the recorder."
        case .writeFailed: "The movie could not be written."
        }
    }
}

/// A disk writer with bounded ingress. Call appendAudio from an analysis/transfer
/// queue with a retained PCM sample buffer and its first sample's uptime.
public final class MovieRecorder: ProgramRecorder, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.onone.visuals.recorder", qos: .utility)
    private let videoCapacity = DispatchSemaphore(value: 3)
    private let audioCapacity = DispatchSemaphore(value: 12)
    private let context: CIContext
    private var session: Session?
    private var finishing = false

    public init(device: any MTLDevice) {
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }

    public func start(recordingTo url: URL) throws {
        try start(recordingTo: url, options: RecordingOptions(), sourceSize: CGSize(width: 1920, height: 1080),
                  capturedAudio: true)
    }

    public func start(recordingTo url: URL, options: RecordingOptions, sourceSize: CGSize, capturedAudio: Bool) throws {
        guard sourceSize.width.isFinite, sourceSize.height.isFinite,
              sourceSize.width > 0, sourceSize.height > 0, sourceSize.width <= 16384, sourceSize.height <= 16384 else {
            throw RecordingError.unsupportedConfiguration
        }
        try queue.sync {
            guard session == nil && !finishing else { throw RecordingError.alreadyRecording }
            session = try Session(url: url, options: options, sourceSize: sourceSize, capturedAudio: capturedAudio)
        }
    }

    public func publish(_ texture: any MTLTexture, at time: SignalTime) {
        publish(OutputFrame(texture: texture, time: time))
    }

    public func publish(_ frame: OutputFrame) {
        guard videoCapacity.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { videoCapacity.signal() }
            autoreleasepool { session?.appendVideo(frame, context: context) }
        }
    }

    public func appendAudio(_ sample: CMSampleBuffer, at time: SignalTime) {
        guard audioCapacity.wait(timeout: .now()) == .success else { return }
        let audio = AudioPacket(sample: sample, time: time)
        queue.async { [self] in
            defer { audioCapacity.signal() }
            session?.appendAudio(audio)
        }
    }

    public func stop() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard let writing = session else {
                    continuation.resume(returning: ())
                    return
                }
                session = nil
                guard writing.didAppendVideo, writing.writer.status == .writing else {
                    let error = writing.writer.error ?? (writing.didAppendVideo ? RecordingError.writeFailed : .noFrames)
                    if writing.writer.status == .writing { writing.writer.cancelWriting() }
                    continuation.resume(throwing: error)
                    return
                }
                finishing = true
                writing.video.markAsFinished()
                writing.audio?.markAsFinished()
                writing.writer.finishWriting { @Sendable [self, writing] in
                    queue.async { [self, writing] in
                        finishing = false
                        if writing.writer.status == .completed {
                            continuation.resume(returning: ())
                        } else {
                            continuation.resume(throwing: writing.writer.error ?? RecordingError.writeFailed)
                        }
                    }
                }
            }
        }
    }
}

private struct AudioPacket: @unchecked Sendable {
    let sample: CMSampleBuffer
    let time: SignalTime
}

// Owned by the serial writer queue, including access after the finish callback.
private final class Session: @unchecked Sendable {
    let writer: AVAssetWriter
    let video: AVAssetWriterInput
    let audio: AVAssetWriterInput?
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let frameSize: CGSize
    var epoch: SignalTime?
    var didAppendVideo = false
    var lastVideo: CMTime = .invalid
    var lastAudio: CMTime = .invalid
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(url: URL, options: RecordingOptions, sourceSize: CGSize, capturedAudio: Bool) throws {
        frameSize = options.aspect.dimensions(fitting: sourceSize)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let settings: [String: Any] = [
            AVVideoCodecKey: options.codec.videoCodec,
            AVVideoWidthKey: Int(frameSize.width),
            AVVideoHeightKey: Int(frameSize.height),
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingError.unsupportedConfiguration
        }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(frameSize.width),
            kCVPixelBufferHeightKey as String: Int(frameSize.height),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        guard writer.canAdd(video) else { throw RecordingError.unsupportedConfiguration }
        writer.add(video)
        if capturedAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000,
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingError.unsupportedConfiguration }
            audio = input
            writer.add(input)
        } else {
            audio = nil
        }
    }

    func appendVideo(_ frame: OutputFrame, context: CIContext) {
        if epoch == nil {
            guard writer.status == .unknown, writer.startWriting() else { return }
            writer.startSession(atSourceTime: .zero)
            epoch = frame.time
        }
        guard writer.status == .writing, let timestamp = relative(frame.time),
              !lastVideo.isValid || timestamp > lastVideo,
              video.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool,
              let image = CIImage(mtlTexture: frame.texture, options: [.colorSpace: colorSpace]) else { return }
        let output = CGRect(origin: .zero, size: frameSize)
        let scale = max(output.width / image.extent.width, output.height / image.extent.height)
        let resize = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let crop = resize.transformed(by: CGAffineTransform(translationX: output.midX - resize.extent.midX,
                                                          y: output.midY - resize.extent.midY))
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferPoolAllocationThresholdKey as String: 6] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return }
        context.render(crop, to: buffer, bounds: output, colorSpace: colorSpace)
        if adaptor.append(buffer, withPresentationTime: timestamp) {
            lastVideo = timestamp
            didAppendVideo = true
        }
    }

    func appendAudio(_ packet: AudioPacket) {
        guard let audio, writer.status == .writing, audio.isReadyForMoreMediaData,
              let timestamp = relative(packet.time), !lastAudio.isValid || timestamp > lastAudio else { return }
        let original = packet.sample.presentationTimeStamp
        guard original.isNumeric, var timings = try? packet.sample.sampleTimingInfos() else { return }
        let offset = timestamp - original
        for index in timings.indices {
            timings[index].presentationTimeStamp = timings[index].presentationTimeStamp + offset
            if timings[index].decodeTimeStamp.isNumeric {
                timings[index].decodeTimeStamp = timings[index].decodeTimeStamp + offset
            }
        }
        guard let retimed = try? CMSampleBuffer(copying: packet.sample, withNewTiming: timings),
              audio.append(retimed) else { return }
        lastAudio = timestamp
    }

    private func relative(_ time: SignalTime) -> CMTime? {
        guard let epoch, time >= epoch else { return nil }
        return CMTime(value: Int64(time.nanoseconds - epoch.nanoseconds), timescale: 1_000_000_000)
    }
}
