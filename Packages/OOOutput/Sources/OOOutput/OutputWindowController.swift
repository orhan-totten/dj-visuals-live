import AppKit
import CoreGraphics
import IOKit.pwr_mgt

@MainActor
public final class OutputWindowController: OutputWindows {
    private struct Entry {
        let window: OutputWindow
        let surface: CursorlessOutputView
        var configuration: OutputConfiguration
    }

    private let makeContent: (OutputConfiguration) -> NSView
    private var entries: [String: Entry] = [:]
    private let sleepAssertion = DisplaySleepAssertion()
    public var onFullscreenChanged: ((String, Bool) -> Void)?
    /// A windowed output was dragged onto another display: (display it was on, display it is on now).
    public var onMovedToDisplay: ((String, String) -> Void)?

    public init(makeSurface: @escaping (OutputConfiguration) -> NSView) {
        makeContent = makeSurface
    }

    public convenience init(makeContent: @escaping () -> NSView) {
        self.init { _ in makeContent() }
    }

    public static var displays: [OutputDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = identifier(for: screen) else { return nil }
            return OutputDisplay(id: id, name: screen.localizedName,
                                 pixels: CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                                height: screen.frame.height * screen.backingScaleFactor))
        }
    }

    public static func identifier(for screen: NSScreen?) -> String? {
        guard let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return number.stringValue
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    public var activeDisplayIDs: Set<String> { Set(entries.keys) }

    public func toggleOutput() {
        if entries.isEmpty {
            openOutput()
        } else {
            closeAll()
        }
    }

    public static func defaultConfiguration(controlScreen: NSScreen?) -> OutputConfiguration? {
        let controlID = identifier(for: controlScreen)
        let display = displays.first { $0.id != controlID } ?? displays.first
        guard let display else { return nil }
        var config = OutputConfiguration(displayID: display.id, name: "Main")
        config.fullscreen = display.id != controlID
        return config
    }

    public func openOutput(preferredControlScreen: NSScreen? = nil) {
        guard let config = Self.defaultConfiguration(controlScreen: preferredControlScreen ?? NSApp.keyWindow?.screen) else {
            return
        }
        show(config)
    }

    public func show(_ configuration: OutputConfiguration) {
        guard let screen = NSScreen.screens.first(where: { Self.identifier(for: $0) == configuration.id }) else { return }
        if var entry = entries[configuration.id] {
            if entry.configuration.fullscreen != configuration.fullscreen {
                entry.window.setFullscreen(configuration.fullscreen, on: screen)
            }
            entry.configuration = configuration
            entries[configuration.id] = entry
            return
        }

        let output = OutputWindow(contentRect: OutputPlacement.windowedFrame(in: screen.visibleFrame),
                                  styleMask: .borderless, backing: .buffered, defer: false)
        output.title = "On One Visuals – \(configuration.name)"
        output.isReleasedWhenClosed = false
        output.backgroundColor = .black
        output.animationBehavior = .none
        output.hasShadow = false
        output.tabbingMode = .disallowed
        let surface = CursorlessOutputView(content: makeContent(configuration))
        output.contentView = surface
        output.setFullscreen(configuration.fullscreen, on: screen)
        let id = configuration.id
        output.onFullscreenChanged = { [weak self] fullscreen in
            self?.entries[id]?.configuration.fullscreen = fullscreen
            self?.onFullscreenChanged?(id, fullscreen)
        }
        output.onDragEnded = { [weak self, weak output] in
            guard let newID = Self.identifier(for: output?.screen), newID != id else { return }
            self?.onMovedToDisplay?(id, newID)
        }
        entries[id] = Entry(window: output, surface: surface, configuration: configuration)
        output.orderFront(nil)
        sleepAssertion.update(active: true)
    }

    public func close(displayID: String) {
        entries.removeValue(forKey: displayID)?.window.close()
        sleepAssertion.update(active: !entries.isEmpty)
    }

    public func closeAll() {
        for id in Array(entries.keys) { close(displayID: id) }
    }

    public func closeDisconnectedOutputs() {
        let connected = Set(Self.displays.map(\.id))
        for id in activeDisplayIDs.subtracting(connected) { close(displayID: id) }
    }

    public func identify(displayID: String) {
        guard let entry = entries[displayID] else { return }
        entry.surface.identify(entry.configuration.name)
    }
}

private final class DisplaySleepAssertion {
    private var id = IOPMAssertionID(0)

    func update(active: Bool) {
        if active && id == 0 {
            var assertion = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString,
                                          IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "On One Visuals is presenting" as CFString, &assertion) == kIOReturnSuccess {
                id = assertion
            }
        } else if !active && id != 0, IOPMAssertionRelease(id) == kIOReturnSuccess {
            id = 0
        }
    }

    deinit { update(active: false) }
}

enum OutputPlacement {
    static func windowedFrame(in visibleFrame: NSRect) -> NSRect {
        let margin: CGFloat = 16
        let width = min(480, visibleFrame.width * 0.38)
        let height = width * 9 / 16
        return NSRect(x: visibleFrame.maxX - width - margin, y: visibleFrame.minY + margin,
                      width: width, height: height)
    }
}

private final class OutputWindow: NSWindow {
    private var isOutputFullscreen = false
    var onFullscreenChanged: ((Bool) -> Void)?
    var onDragEnded: (() -> Void)?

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

    private func changeFullscreen(_ fullscreen: Bool, on screen: NSScreen) {
        setFullscreen(fullscreen, on: screen)
        onFullscreenChanged?(fullscreen)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown && event.clickCount == 2, let screen {
            changeFullscreen(!isOutputFullscreen, on: screen)
            return
        }
        // Borderless, so there is no title bar: dragging anywhere on a windowed output moves it.
        if event.type == .leftMouseDown && event.clickCount == 1 && !isOutputFullscreen {
            performDrag(with: event)
            onDragEnded?()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat, let screen else { return }
        if event.keyCode == 53 && isOutputFullscreen {
            changeFullscreen(false, on: screen)
        } else if event.charactersIgnoringModifiers?.lowercased() == "f",
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            changeFullscreen(!isOutputFullscreen, on: screen)
        }
    }
}

private final class CursorlessOutputView: NSView {
    private let invisibleCursor = NSCursor(
        image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true },
        hotSpot: .zero
    )
    private var identification: NSTextField?
    private var identificationTask: Task<Void, Never>?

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

    override func resetCursorRects() { addCursorRect(bounds, cursor: invisibleCursor) }

    func identify(_ name: String) {
        identificationTask?.cancel()
        identification?.removeFromSuperview()
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 48, weight: .bold)
        label.textColor = .white
        label.backgroundColor = .black
        label.drawsBackground = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        identification = label
        identificationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.identification?.removeFromSuperview()
            self?.identification = nil
        }
    }
}
