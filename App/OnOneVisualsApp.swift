import SwiftUI

@main
struct OnOneVisualsApp: App {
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
    }
}
