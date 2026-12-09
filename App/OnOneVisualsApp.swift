import Metal
import OOCore
import OOOutput
import OOSim
import SwiftUI

@main
struct OnOneVisualsApp: App {
    private let session = PulseSession()

    var body: some Scene {
        Window("On One Visuals", id: "control") {
            if let session {
                ControlView(session: session)
            } else {
                ContentUnavailableView("Metal is unavailable", systemImage: "display")
                    .frame(minWidth: 480, minHeight: 320)
            }
        }
        .defaultSize(width: 720, height: 460)
    }
}

@MainActor
private final class PulseSession {
    let device: MTLDevice
    let signals: SignalBus
    let outputs: OutputWindowController
    private let timer: DispatchSourceTimer
    private var didOpenInitialOutput = false

    init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        let signals = SignalBus()
        self.signals = signals
        outputs = OutputWindowController { MetalRenderView(device: device, signals: signals) }

        let pulse = PulseSimulator()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.onone.visuals.simulator"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        // Runs on the simulator queue, so it must not inherit the main actor's isolation.
        timer.setEventHandler { @Sendable in signals.publish(audio: pulse.sample(at: .now)) }
        timer.resume()
        self.timer = timer
    }

    func openInitialOutput(from window: NSWindow) {
        guard !didOpenInitialOutput else { return }
        didOpenInitialOutput = true
        outputs.openOutput(preferredControlScreen: window.screen)
    }
}

private struct ControlView: View {
    let session: PulseSession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Program")
                    .font(.headline)
                Spacer()
                Button("Toggle Output", action: session.outputs.toggleOutput)
                    .keyboardShortcut("o", modifiers: [])
                    .help("Show or hide the output window (O)")
            }
            .padding(12)
            ProgramMonitor(session: session)
        }
        .frame(minWidth: 480, minHeight: 320)
        .preferredColorScheme(.dark)
    }
}

private struct ProgramMonitor: NSViewRepresentable {
    let session: PulseSession

    func makeNSView(context: Context) -> MetalRenderView {
        MetalRenderView(device: session.device, signals: session.signals, onAttach: session.openInitialOutput)
    }

    func updateNSView(_ nsView: MetalRenderView, context: Context) {}
}
