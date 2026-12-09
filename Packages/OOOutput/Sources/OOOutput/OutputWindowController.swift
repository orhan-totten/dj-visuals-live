import AppKit

@MainActor
public final class OutputWindowController: OutputWindows {
    private let makeContent: () -> NSView
    private var window: OutputWindow?

    public init(makeContent: @escaping () -> NSView) {
        self.makeContent = makeContent
    }

    public func toggleOutput() {
        if let window {
            window.close()
            self.window = nil
        } else {
            openOutput()
        }
    }

    public func openOutput(preferredControlScreen: NSScreen? = nil) {
        let screens = NSScreen.screens
        guard window == nil, let primary = screens.first else { return }
        let controlScreen = preferredControlScreen ?? NSApp.keyWindow?.screen ?? primary
        let external = screens.first { $0.frame != controlScreen.frame }
        let screen = external ?? controlScreen

        let output = OutputWindow(
            contentRect: OutputPlacement.windowedFrame(in: screen.visibleFrame),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        output.title = "On One Output"
        output.isReleasedWhenClosed = false
        output.backgroundColor = .black
        output.animationBehavior = .none
        output.hasShadow = false
        output.contentView = CursorlessOutputView(content: makeContent())
        if external != nil {
            output.setFullscreen(true, on: screen)
        }
        output.orderFront(nil)
        window = output
    }
}

enum OutputPlacement {
    static func windowedFrame(in visibleFrame: NSRect) -> NSRect {
        let margin: CGFloat = 16
        let width = min(480, visibleFrame.width * 0.38)
        let height = width * 9 / 16
        return NSRect(
            x: visibleFrame.maxX - width - margin, y: visibleFrame.minY + margin,
            width: width, height: height
        )
    }
}

private final class OutputWindow: NSWindow {
    private var isOutputFullscreen = false

    override var canBecomeKey: Bool { true }

    func setFullscreen(_ fullscreen: Bool, on screen: NSScreen) {
        isOutputFullscreen = fullscreen
        if fullscreen {
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            setFrame(screen.frame, display: true)
        } else {
            collectionBehavior = []
            level = .normal
            setFrame(OutputPlacement.windowedFrame(in: screen.visibleFrame), display: true)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown && event.clickCount == 2, let screen {
            setFullscreen(!isOutputFullscreen, on: screen)
            return
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat, let screen else { return }
        if event.keyCode == 53 && isOutputFullscreen {
            setFullscreen(false, on: screen)
        } else if event.charactersIgnoringModifiers?.lowercased() == "f",
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            setFullscreen(!isOutputFullscreen, on: screen)
        }
    }
}

private final class CursorlessOutputView: NSView {
    private let invisibleCursor = NSCursor(
        image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true },
        hotSpot: .zero
    )

    init(content: NSView) {
        super.init(frame: .zero)
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(content:)") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: invisibleCursor)
    }
}
