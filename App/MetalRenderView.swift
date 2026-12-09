import AppKit
import Metal
import OOCore
import OORender
import QuartzCore

final class MetalRenderView: NSView {
    private let metalLayer = CAMetalLayer()
    private let device: MTLDevice
    private let signals: SignalBus
    private let onAttach: ((NSWindow) -> Void)?
    private var renderer: PulseDisplayRenderer?

    init(device: MTLDevice, signals: SignalBus, onAttach: ((NSWindow) -> Void)? = nil) {
        self.device = device
        self.signals = signals
        self.onAttach = onAttach
        super.init(frame: .zero)

        metalLayer.device = device
        metalLayer.pixelFormat = RenderFormat.programPixelFormat
        metalLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(device:signals:)") }

    override func makeBackingLayer() -> CALayer { metalLayer }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            renderer = nil
            return
        }
        if renderer == nil {
            updateDrawableSize()
            renderer = PulseDisplayRenderer(layer: metalLayer, device: device, signals: signals)
            onAttach?(window)
        }
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let size = convertToBacking(bounds).size
        if size.width > 0, size.height > 0, size != metalLayer.drawableSize {
            metalLayer.contentsScale = window?.backingScaleFactor ?? 1
            metalLayer.drawableSize = size
        }
    }
}
