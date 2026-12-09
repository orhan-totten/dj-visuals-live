import AppKit
import Metal
import QuartzCore
import os

public final class FrameDisplayView: NSView {
    private let metalLayer = CAMetalLayer()
    private let worker: DisplayWorker?
    public var onDrawableSizeChanged: ((CGSize) -> Void)?

    public init(device: any MTLDevice, frames: OutputFrames, blitter: OutputBlitter, aspect: OutputAspect) {
        worker = device.makeCommandQueue().map {
            DisplayWorker(queue: $0, frames: frames, blitter: blitter, aspect: aspect)
        }
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(device:frames:blitter:aspect:)") }

    public func setAspect(_ aspect: OutputAspect) { worker?.aspect.withLock { $0 = aspect } }

    public override func makeBackingLayer() -> CALayer { metalLayer }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            worker?.stop()
        } else {
            updateDrawableSize()
            worker?.start(layer: metalLayer)
        }
    }

    public override func layout() {
        super.layout()
        updateDrawableSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let size = convertToBacking(bounds).size
        guard size.width >= 1, size.height >= 1, size != metalLayer.drawableSize else { return }
        metalLayer.contentsScale = window?.backingScaleFactor ?? 1
        metalLayer.drawableSize = size
        onDrawableSizeChanged?(size)
    }
}

private final class DisplayWorker {
    let aspect: OSAllocatedUnfairLock<OutputAspect>
    private let queue: any MTLCommandQueue
    private let frames: OutputFrames
    private let blitter: OutputBlitter
    private var thread: Thread?

    init(queue: any MTLCommandQueue, frames: OutputFrames, blitter: OutputBlitter, aspect: OutputAspect) {
        self.queue = queue
        self.frames = frames
        self.blitter = blitter
        self.aspect = OSAllocatedUnfairLock(initialState: aspect)
    }

    func start(layer: CAMetalLayer) {
        guard thread == nil else { return }
        let surface = DisplayLayer(layer: layer)
        let worker = Thread { @Sendable [queue, frames, blitter, aspect] in
            let delegate = DisplayLinkDelegate(queue: queue, frames: frames, blitter: blitter, aspect: aspect)
            let link = CAMetalDisplayLink(metalLayer: surface.layer)
            let runLoop = RunLoop.current
            let keepAlive = NSMachPort()
            runLoop.add(keepAlive, forMode: .default)
            link.delegate = delegate
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: runLoop, forMode: .default)
            withExtendedLifetime(delegate) {
                while !Thread.current.isCancelled {
                    autoreleasepool { _ = runLoop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1)) }
                }
            }
            link.invalidate()
            runLoop.remove(keepAlive, forMode: .default)
        }
        worker.name = "On One Output Display"
        worker.qualityOfService = .userInteractive
        thread = worker
        worker.start()
    }

    func stop() {
        thread?.cancel()
        thread = nil
    }

    deinit { thread?.cancel() }
}

// AppKit updates the layer geometry. Only the display-link worker acquires drawables.
private struct DisplayLayer: @unchecked Sendable { let layer: CAMetalLayer }

private final class DisplayLinkDelegate: NSObject, CAMetalDisplayLinkDelegate {
    let queue: any MTLCommandQueue
    let frames: OutputFrames
    let blitter: OutputBlitter
    let aspect: OSAllocatedUnfairLock<OutputAspect>

    init(queue: any MTLCommandQueue, frames: OutputFrames, blitter: OutputBlitter,
         aspect: OSAllocatedUnfairLock<OutputAspect>) {
        self.queue = queue
        self.frames = frames
        self.blitter = blitter
        self.aspect = aspect
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard let buffer = queue.makeCommandBuffer() else { return }
        let frame = frames.current()
        let mode = aspect.withLock { $0 }
        blitter.encode(frame?.texture, to: update.drawable.texture, in: buffer, aspect: mode)
        buffer.addCompletedHandler { @Sendable _ in withExtendedLifetime(frame) {} }
        buffer.present(update.drawable)
        buffer.commit()
    }
}
