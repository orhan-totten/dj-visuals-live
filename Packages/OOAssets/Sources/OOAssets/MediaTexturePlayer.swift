import AVFoundation
import Foundation
import ImageIO
import Metal
import os

/// Pre-roll this player on a background task before switching the renderer to it.
public final class MediaTexturePlayer: @unchecked Sendable {
    public let duration: Double
    public let nominalFrameRate: Double
    public let hasAlpha: Bool
    private let decoder: TextureDecoder
    private let worker = DispatchQueue(label: "com.ononevisuals.media-decode", qos: .userInitiated)
    private let state: OSAllocatedUnfairLock<State>

    private struct State: Sendable {
        var ready: [MediaTextureFrame]
        var current: MediaTextureFrame?
        var pending: Double?
        var lastRequested: Double?
        var scheduled = false
        var error: String?
    }

    private init(decoder: TextureDecoder, initial: [MediaTextureFrame], current: MediaTextureFrame?) {
        self.decoder = decoder
        duration = decoder.source.duration
        nominalFrameRate = decoder.source.fps
        hasAlpha = decoder.source.hasAlpha
        state = OSAllocatedUnfairLock(initialState: State(ready: initial, current: current))
    }

    public static func preroll(asset: AssetRecord, in library: ManagedAssetLibrary, device: any MTLDevice,
                               at seconds: Double = 0) async throws -> MediaTexturePlayer {
        let url = try library.mediaURL(for: asset)
        let preparation = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            let source: TextureMediaSource
            do {
                source = try await TextureMediaSource.open(url: url, asset: asset)
            } catch {
                if access { url.stopAccessingSecurityScopedResource() }
                throw error
            }
            let decoder = TextureDecoder(source: source, device: device, scopedURL: access ? url : nil)
            let time = min(source.duration.nextDown, max(0, seconds))
            let initial = try decoder.preroll(seconds)
            return MediaTexturePlayer(decoder: decoder, initial: initial, current: initial.last { $0.contains(time) })
        }
        return try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
    }

    /// Schedules decode-ahead and returns a ready frame or the previous frame.
    /// A nil result means the caller should hold its own previous frame for this render tick.
    public func frame(at seconds: Double) -> MediaTextureFrame? {
        guard seconds.isFinite else { return nil }
        let position = min(duration.nextDown, max(0, seconds))
        let result = state.withLockIfAvailable { state -> (MediaTextureFrame?, Bool) in
            var schedule = false
            if let ready = state.ready.last(where: { $0.contains(position) }) { state.current = ready }
            if state.lastRequested != position {
                state.lastRequested = position
                state.pending = position
                if !state.scheduled {
                    state.scheduled = true
                    schedule = true
                }
            }
            return (state.current, schedule)
        }
        if result?.1 == true {
            worker.async { @Sendable [weak self] in self?.drainRequests() }
        }
        return result?.0
    }

    public var lastDecodeError: String? { state.withLock { $0.error } }

    private func drainRequests() {
        // A busy producer can replace the pending request without building a decode backlog.
        while let time = state.withLock({ state -> Double? in
            let pending = state.pending
            state.pending = nil
            if pending == nil { state.scheduled = false }
            return pending
        }) {
            do {
                let ready = try decoder.prefetch(time)
                state.withLock {
                    $0.ready = ready
                    $0.error = nil
                }
            } catch {
                state.withLock { $0.error = error.localizedDescription }
            }
        }
    }
}

private enum TextureMediaSource {
    case video(VideoSource)
    case images(urls: [URL], animation: CGImageSource?, ends: [Double], hasAlpha: Bool)

    var fps: Double {
        switch self {
        case .video(let video): video.frameRate
        case .images(_, _, let ends, _): Double(ends.count) / (ends.last ?? 1)
        }
    }

    var duration: Double {
        switch self {
        case .video(let video): video.duration
        case .images(_, _, let ends, _): ends.last ?? 1
        }
    }

    var hasAlpha: Bool {
        switch self {
        case .video(let video): video.hasAlpha
        case .images(_, _, _, let hasAlpha): hasAlpha
        }
    }

    static func open(url: URL, asset: AssetRecord) async throws -> Self {
        switch asset.kind {
        case .video:
            return .video(try await VideoSource.open(url))
        case .imageSequence:
            let frames = try AssetSource.sequenceFrames(in: url)
            let fps = asset.metadata?.framesPerSecond ?? 30
            guard fps.isFinite, (1...240).contains(fps) else {
                throw AssetError.invalidMedia("Sequence frame rate must be between 1 and 240 fps.")
            }
            return .images(urls: frames, animation: nil, ends: (1...frames.count).map { Double($0) / fps },
                           hasAlpha: asset.metadata?.hasAlpha == true)
        case .image:
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw AssetError.invalidMedia(url.lastPathComponent)
            }
            var end = 0.0
            let ends = AssetImages.animationDelays(image).map {
                end += $0
                return end
            }
            return .images(urls: [url], animation: ends.isEmpty ? nil : image, ends: ends.isEmpty ? [1] : ends,
                           hasAlpha: asset.metadata?.hasAlpha == true)
        default:
            throw AssetError.unsupportedFormat(asset.kind.rawValue)
        }
    }
}

/// All mutable decoder state is owned by one playback queue after initialization.
private final class TextureDecoder {
    let source: TextureMediaSource
    let uploader: MediaTextureUploader
    private let scopedURL: URL?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var queuedSample: CMSampleBuffer?
    private var lastSampleTime: Double = 0
    private var cache: [MediaTextureFrame] = []
    private var beginning: [MediaTextureFrame] = []
    private var lastPosition = 0.0

    init(source: TextureMediaSource, device: any MTLDevice, scopedURL: URL?) {
        self.source = source
        self.uploader = MediaTextureUploader(device: device)
        self.scopedURL = scopedURL
    }

    deinit {
        reader?.cancelReading()
        scopedURL?.stopAccessingSecurityScopedResource()
    }

    func preroll(_ seconds: Double) throws -> [MediaTextureFrame] {
        guard seconds.isFinite else { throw AssetError.invalidMedia("Invalid video cue time.") }
        let start = min(source.duration.nextDown, max(0, seconds))
        _ = try prefetch(0)
        beginning = Array(cache.prefix(3))
        return try prefetch(start)
    }

    func prefetch(_ time: Double) throws -> [MediaTextureFrame] {
        try Task.checkCancellation()
        switch source {
        case .video(let video):
            try loadVideo(video, time: time)
        case .images(let urls, let animation, let ends, _):
            try loadImages(urls, animation: animation, ends: ends, time: time)
        }
        lastPosition = time
        return beginning + cache
    }

    private func loadImages(_ urls: [URL], animation: CGImageSource?, ends: [Double], time: Double) throws {
        // Binary search covers very long image sequences without walking the frame list per display tick.
        var lower = 0
        var upper = ends.count
        while lower < upper {
            let midpoint = (lower + upper) / 2
            if time < ends[midpoint] { upper = midpoint } else { lower = midpoint + 1 }
        }
        let index = min(lower, ends.count - 1)
        let range = max(0, index - 2)...min(ends.count - 1, index + 3)
        cache = try range.map { frame in
            let start = frame == 0 ? 0 : ends[frame - 1]
            if let existing = cache.first(where: { $0.time == start }) { return existing }
            let image = try animation.map { try AssetImages.frame(from: $0, index: frame) } ??
                AssetImages.frame(at: urls[frame])
            return try MediaTextureFrame(texture: uploader.texture(image), time: start, endTime: ends[frame])
        }
    }

    private func loadVideo(_ video: VideoSource, time: Double) throws {
        let step = 1 / video.frameRate
        let forwards = time >= lastPosition
        let ahead = min(video.duration, time + (forwards ? 3 : 1) * step)
        let behind = max(0, time - (forwards ? 3 : 10) * step)
        let covering = cache.first { $0.contains(time) }
        if reader == nil || (covering == nil && (time < (cache.first?.time ?? 0) || time > lastSampleTime + 0.35)) {
            reader?.cancelReading()
            (reader, output) = try video.makeReader(at: behind)
            queuedSample = nil
            lastSampleTime = behind
        }
        if !forwards, let first = cache.first, first.time > 0, time <= first.time + 2 * step {
            reader?.cancelReading()
            (reader, output) = try video.makeReader(at: behind)
            queuedSample = nil
            lastSampleTime = behind
        }
        cache.removeAll { $0.endTime <= behind || $0.time > ahead + 2 * step }
        while let sample = queuedSample ?? output?.nextVideoSample() {
            try Task.checkCancellation()
            let start = max(0, (CMSampleBufferGetPresentationTimeStamp(sample) - video.range.start).seconds)
            guard start.isFinite else { throw AssetError.invalidMedia("Invalid video frame timestamp.") }
            if start > ahead, !cache.isEmpty {
                queuedSample = sample
                break
            }
            queuedSample = nil
            lastSampleTime = start
            let sampleDuration = CMSampleBufferGetDuration(sample).seconds
            let end = min(video.duration, start + (sampleDuration.isFinite && sampleDuration > 0 ? sampleDuration : step))
            if end > behind, !cache.contains(where: { abs($0.time - start) < 0.00001 }) {
                cache.append(try uploader.frame(sample: sample, source: video, time: start, end: end))
            }
        }
        if reader?.status == .failed {
            throw reader?.error ?? AssetError.unsupportedVideoCodec(video.codec)
        }
        cache.sort { $0.time < $1.time }
        if cache.count > 20 { cache.removeFirst(cache.count - 20) }
        guard !cache.isEmpty || !beginning.isEmpty else { throw AssetError.invalidMedia("Video has no decoded frames.") }
    }
}
