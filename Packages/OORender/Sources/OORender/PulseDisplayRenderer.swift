import Foundation
import Metal
import OOCore
import QuartzCore

/// Drives one drawable surface on its own display link run loop.
public final class PulseDisplayRenderer {
    private let worker: Thread

    public init?(layer: CAMetalLayer, device: MTLDevice, signals: SignalBus) {
        guard let queue = device.makeCommandQueue() else { return nil }

        let displayLayer = DisplayLayer(layer: layer)
        worker = Thread {
            let renderer = DisplayLinkDelegate(queue: queue, signals: signals)
            let link = CAMetalDisplayLink(metalLayer: displayLayer.layer)
            let runLoop = RunLoop.current
            let keepAlive = NSMachPort()
            runLoop.add(keepAlive, forMode: .default)
            link.delegate = renderer
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: runLoop, forMode: .default)

            withExtendedLifetime(renderer) {
                while !Thread.current.isCancelled {
                    autoreleasepool {
                        _ = runLoop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
                    }
                }
            }
            link.invalidate()
            runLoop.remove(keepAlive, forMode: .default)
        }
        worker.name = "On One Metal Display"
        worker.qualityOfService = .userInteractive
        worker.start()
    }

    deinit {
        worker.cancel()
    }
}

// AppKit configures the layer on the main thread. The worker associates it with
// its display link and then gets drawables solely through the link's updates.
private struct DisplayLayer: @unchecked Sendable {
    let layer: CAMetalLayer
}

private final class DisplayLinkDelegate: NSObject, CAMetalDisplayLinkDelegate {
    private let queue: MTLCommandQueue
    private let signals: SignalBus
    private let scene = PulseScene()
    private var previousSignals = SignalSnapshot()
    private var size = CGSize.zero

    init(queue: MTLCommandQueue, signals: SignalBus) {
        self.queue = queue
        self.signals = signals
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        let drawable = update.drawable
        let texture = drawable.texture
        let drawableSize = CGSize(width: texture.width, height: texture.height)
        if drawableSize != size {
            size = drawableSize
            scene.resize(to: size, scale: 1)
        }
        previousSignals = signals.snapshot(previous: previousSignals)
        let time = SignalTime(nanoseconds: UInt64(update.targetPresentationTimestamp * 1_000_000_000))
        scene.update(context: FrameContext(signals: previousSignals, time: time))
        scene.encode(into: commandBuffer, target: texture)
        commandBuffer.commit()
        drawable.present()
    }
}
