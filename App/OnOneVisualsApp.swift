import AppKit
import SwiftUI

@main
struct OnOneVisualsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session = ShowSession()

    var body: some Scene {
        Window("On One Visuals", id: "control") {
            if let session {
                ControlWindow(session: session)
            } else {
                ContentUnavailableView("Metal is unavailable", systemImage: "display",
                                       description: Text("On One Visuals needs an Apple Silicon GPU."))
                    .frame(minWidth: 480, minHeight: 320)
            }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(before: .windowList) { ShowControlsButton() }
        }
    }
}

/// Brings the control panel back when it is minimised, hidden behind the output, or closed.
@MainActor
enum ControlPanel {
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "control" }
    }

    /// Returns false when the window no longer exists and has to be opened again.
    @discardableResult
    static func bringToFront() -> Bool {
        guard let window else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }
}

private struct ShowControlsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Controls") {
            if !ControlPanel.bringToFront() { openWindow(id: "control") }
        }
        .keyboardShortcut("0", modifiers: .command)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The output window counts as visible, so AppKit would otherwise ignore a Dock click
    /// while the control panel sits minimised.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !ControlPanel.bringToFront()
    }
}
