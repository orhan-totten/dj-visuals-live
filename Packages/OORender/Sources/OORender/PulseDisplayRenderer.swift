import Foundation
import Metal
import OOCore
import OSLog
import os
import QuartzCore

public struct DisplayRenderStatus: Sendable {
    public let frame: RenderStatus?
    public let fps: Double
    public let gpuFrameSeconds: Double
    public let droppedFrames: Int
    public let watchdogRestarts: Int
}

/// Drives one drawable surface on its own display link run loop.
public final class PulseDisplayRenderer {
    private let supervisor: DisplaySupervisor

    public init?(layer: CAMetalLayer, device: any MTLDevice, signals: SignalBus) {
        supervisor = DisplaySupervisor(layer: layer, device: device, signals: signals)
        supervisor.start()
    }

    public var status: DisplayRenderStatus { supervisor.status }

    public func panic() { supervisor.panic() }

    deinit { supervisor.stop() }
}

// The layer is configured by AppKit. Workers get drawables through the display link
// and each owns its command queue, scene and graph. The supervisor owns worker lifetimes.
private final class DisplaySupervisor: @unchecked Sendable {
    private let layer: CAMetalLayer
    private let device: any MTLDevice
    private let outputFormat: MTLPixelFormat
    private let signals: SignalBus
    private let supervision = DispatchQueue(label: "com.onone.visuals.render.watchdog")
    private let logger = Logger(subsystem: OOLog.subsystem, category: "Render watchdog")
    private let published = OSAllocatedUnfairLock(initialState: DisplayRenderStatus(
        frame: nil, fps: 0, gpuFrameSeconds: 0, droppedFrames: 0, watchdogRestarts: 0
    ))

    private var timer: (any DispatchSourceTimer)?
    private var pipelines: RenderPipelines?
    private var active: (thread: Thread, ticket: DisplayTicket)?
    private var retired: [Thread] = []
    private var restartCount = 0
    private var droppedFrames = 0
    private var panicPending = false

    init(layer: CAMetalLayer, device: any MTLDevice, signals: SignalBus) {
        self.layer = layer
        self.device = device
        outputFormat = layer.pixelFormat
        self.signals = signals
    }

    var status: DisplayRenderStatus { published.withLock { $0 } }

    func start() {
        supervision.async { [self] in
            do {
                pipelines = try RenderPipelines(device: device, outputPixelFormat: outputFormat)
            } catch {
                logger.error("Could not prepare the Metal frame graph: \(String(describing: error), privacy: .public)")
            }
            let timer = DispatchSource.makeTimerSource(queue: supervision)
            timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(5))
            timer.setEventHandler { @Sendable [weak self] in self?.check() }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        supervision.async { [self] in
            timer?.cancel()
            timer = nil
            retire()
        }
    }

    func panic() {
        supervision.async { [self] in
            if let active { active.ticket.requestPanic() } else { panicPending = true }
        }
    }

    private func check() {
        if let active {
            let snapshot = active.ticket.snapshot()
            if active.thread.isFinished || snapshot.heartbeat.hasStalled(at: .now) {
                logger.error("Display renderer stopped making progress. Recreating its graph and command queue.")
                restartCount += 1
                droppedFrames += snapshot.droppedFrames
                retire()
                publish(frame: nil, fps: 0, gpu: 0, dropped: droppedFrames)
            } else {
                publish(frame: snapshot.frame, fps: snapshot.fps, gpu: snapshot.gpuFrameSeconds,
                        dropped: droppedFrames + snapshot.droppedFrames)
                return
            }
        }
        retired.removeAll { $0.isFinished }
        // A blocked driver call cannot be interrupted. Bound the number of retired workers.
        guard retired.count < 2 else { return }
        launch()
    }

    private func publish(frame: RenderStatus?, fps: Double, gpu: Double, dropped: Int) {
        published.withLock { $0 = DisplayRenderStatus(frame: frame, fps: fps, gpuFrameSeconds: gpu,
                                                      droppedFrames: dropped, watchdogRestarts: restartCount) }
    }

    private func retire() {
        guard let active else { return }
        active.ticket.invalidate()
        active.thread.cancel()
        retired.append(active.thread)
        self.active = nil
    }

    private func launch() {
        let ticket = DisplayTicket()
        if panicPending {
            ticket.requestPanic()
            panicPending = false
        }
        let thread = Thread { @Sendable [self, ticket, pipelines] in
            guard !Thread.current.isCancelled, let queue = device.makeCommandQueue() else { return }
            let renderer = DisplayLinkDelegate(queue: queue, signals: signals, pipelines: pipelines, ticket: ticket)
            let link = CAMetalDisplayLink(metalLayer: layer)
            let runLoop = RunLoop.current
            let keepAlive = NSMachPort()
            runLoop.add(keepAlive, forMode: .default)
            link.delegate = renderer
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
            link.add(to: runLoop, forMode: .default)

            withExtendedLifetime(renderer) {
                while !Thread.current.isCancelled {
                    autoreleasepool {
                        ticket.heartbeat()
                        _ = runLoop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
                    }
                }
            }
            link.invalidate()
            runLoop.remove(keepAlive, forMode: .default)
        }
        thread.name = "On One Metal Display"
        thread.qualityOfService = .userInteractive
        active = (thread, ticket)
        thread.start()
    }
}

private final class DisplayLinkDelegate: NSObject, CAMetalDisplayLinkDelegate {
    private let queue: any MTLCommandQueue
    private let signals: SignalBus
    private let ticket: DisplayTicket
    private let graph: MetalFrameGraph?
    // The clear pass keeps a stable output if the compositor library fails to prepare.
    private let fallback = PulseScene()
    private var previousSignals = SignalSnapshot()
    private var previousPresentation: Double?
    private var size = CGSize.zero
    private let logger = Logger(subsystem: OOLog.subsystem, category: "Renderer")

    init(queue: any MTLCommandQueue, signals: SignalBus, pipelines: RenderPipelines?, ticket: DisplayTicket) {
        self.queue = queue
        self.signals = signals
        self.ticket = ticket
        if let pipelines {
            graph = try? MetalFrameGraph(pipelines: pipelines, program: RenderLook(a: RenderScene(PulseScene())))
        } else {
            graph = nil
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard let previousGPUTime = ticket.beginFrame() else { return }
        guard let commandBuffer = queue.makeCommandBuffer() else {
            ticket.finish(gpuSeconds: 0, completed: false)
            return
        }
        let drawable = DisplayDrawable(drawable: update.drawable)
        let texture = drawable.drawable.texture
        let drawableSize = CGSize(width: texture.width, height: texture.height)
        if drawableSize != size {
            size = drawableSize
            graph?.resize(to: size, scale: 1)
        }
        previousSignals = signals.snapshot(previous: previousSignals)
        let time = SignalTime(nanoseconds: UInt64(update.targetPresentationTimestamp * 1_000_000_000))
        let frame = FrameContext(signals: previousSignals, time: time)
        let now = update.targetPresentationTimestamp
        let interval = previousPresentation.map { now - $0 } ?? 0
        previousPresentation = now
        let lastStatus = graph?.completedStatus()
        let previousInvalidCount = ticket.snapshot().frame?.invalidFrameCount ?? 0
        if let lastStatus, lastStatus.invalidFrameCount > 0, previousInvalidCount <= 0 {
            graph?.report("A scene or effect produced a non-finite frame. Holding the last good frame.")
        }
        ticket.publish(frame: lastStatus, interval: interval)
        if let graph {
            if ticket.consumePanic() { graph.panic(restoring: GlobalEffects()) }
            graph.governor.observe(frameSeconds: max(interval, previousGPUTime), at: time,
                                   thermal: ProcessInfo.processInfo.thermalState)
            graph.encode(context: frame, into: commandBuffer, target: texture)
        } else {
            // Keep the fallback stationary when the limiter is unavailable.
            fallback.encode(into: commandBuffer, target: texture)
        }
        guard ticket.isActive else { return }
        commandBuffer.addCompletedHandler { @Sendable [ticket, logger, drawable] commandBuffer in
            let completed = commandBuffer.status == .completed
            if !completed {
                let message = commandBuffer.error?.localizedDescription ?? "Unknown Metal error"
                logger.error("Metal submission failed: \(message, privacy: .public)")
            }
            if completed && ticket.isActive { drawable.drawable.present() }
            ticket.finish(gpuSeconds: max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime), completed: completed)
        }
        commandBuffer.commit()
    }
}

// CAMetalDrawable is used here only for presenting a completed Metal submission.
private struct DisplayDrawable: @unchecked Sendable {
    let drawable: any CAMetalDrawable
}

private final class DisplayTicket: Sendable {
    struct State {
        var heartbeat = RenderHeartbeat(at: .now)
        var active = true
        var pendingPanic = false
        var frame: RenderStatus?
        var fps = 0.0
        var gpuFrameSeconds = 0.0
        var droppedFrames = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isActive: Bool { state.withLock { $0.active } }

    func snapshot() -> State { state.withLock { $0 } }

    func invalidate() { state.withLock { $0.active = false } }

    func heartbeat() { state.withLock { $0.heartbeat.pulse(at: .now) } }

    func requestPanic() { state.withLock { $0.pendingPanic = true } }

    func consumePanic() -> Bool {
        state.withLock {
            let pending = $0.pendingPanic
            $0.pendingPanic = false
            return pending
        }
    }

    func beginFrame() -> Double? {
        state.withLock {
            guard $0.active else { return nil }
            guard $0.heartbeat.begin(at: .now) else {
                $0.droppedFrames += 1
                return nil
            }
            return $0.gpuFrameSeconds
        }
    }

    func finish(gpuSeconds: Double, completed: Bool) {
        state.withLock {
            $0.heartbeat.finish(at: .now, succeeded: completed)
            $0.gpuFrameSeconds = gpuSeconds
            if !completed { $0.droppedFrames += 1 }
        }
    }

    func publish(frame: RenderStatus?, interval: Double) {
        state.withLock {
            $0.frame = frame
            if interval > 0 {
                let fps = 1 / interval
                $0.fps = $0.fps == 0 ? fps : $0.fps + 0.12 * (fps - $0.fps)
            }
        }
    }
}
