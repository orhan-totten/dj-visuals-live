import COOAudio
import OOCore

/// Preallocated single-producer/single-consumer stereo capture buffer.
/// The producer drops incoming frames when full. The timestamps expose any resulting gap.
public final class PCMBuffer: @unchecked Sendable {
    public typealias Frame = OOPCMFrame
    let storage: OpaquePointer

    public init(capacity: Int = 16_384) {
        guard let storage = OOPCMBufferCreate(capacity) else {
            preconditionFailure("Could not allocate PCM buffer")
        }
        self.storage = storage
    }

    deinit { OOPCMBufferDestroy(storage) }

    public var droppedFrames: UInt64 { OOPCMBufferDroppedFrames(storage) }

    /// Call from the sole consumer.
    public func read(into frames: UnsafeMutableBufferPointer<Frame>) -> Int {
        OOPCMBufferRead(storage, frames.baseAddress, frames.count)
    }

    /// Feed simulator or fixture audio when Core Audio capture is stopped.
    /// Call from the sole producer. A missing right channel duplicates mono.
    @discardableResult
    public func write(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>? = nil,
                      sampleRate: Double, at time: SignalTime) -> Int {
        let right = right ?? left
        guard let leftSamples = left.baseAddress, let rightSamples = right.baseAddress,
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate) else { return 0 }
        return OOPCMBufferWrite(storage, leftSamples, 1, rightSamples, 1,
                                min(left.count, right.count), time.nanoseconds, sampleRate)
    }
}
