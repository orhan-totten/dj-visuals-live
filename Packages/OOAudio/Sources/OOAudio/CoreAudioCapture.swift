import AppKit
import AVFoundation
import COOAudio
import CoreAudio
import Foundation

public extension AudioInput {
    static let serato = AudioInput(id: "serato", name: "Serato DJ Pro", kind: .processTap)
    /// Everything the Mac is playing, from any app, whatever the output device.
    static let systemAudio = AudioInput(id: "system", name: "All Mac audio", kind: .processTap)

    static func process(_ pid: pid_t) -> AudioInput {
        AudioInput(id: "pid:\(pid)", name: "Process \(pid)", kind: .processTap)
    }
}

public enum AudioCaptureError: LocalizedError, Equatable {
    case invalidInput
    case unsupportedFormat
    case microphonePermission
    case systemAudio(OSStatus)
    case coreAudio(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidInput: "The selected audio source is invalid."
        case .unsupportedFormat: "The audio source has an unsupported PCM format."
        case .microphonePermission: "Microphone access is required for the selected input."
        case .systemAudio(let status): "Could not start system audio capture (Core Audio \(status))."
        case .coreAudio(let status): "Core Audio could not open the input (\(status))."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .microphonePermission:
            "Allow On One Visuals under System Settings → Privacy & Security → Microphone, then select the input again."
        case .systemAudio:
            "Check On One Visuals under System Settings → Privacy & Security → Screen & System Audio Recording, then select the source again. You can also select a mixer or loopback input."
        default:
            nil
        }
    }
}

public enum AudioCaptureStatus: Equatable, Sendable {
    case stopped
    case waiting(AudioInput)
    case running(AudioInput, sampleRate: Double)
    case failed(AudioInput, AudioCaptureError)
}

/// Owns one HAL producer. Source selection and restart checks run on a control queue.
public final class CoreAudioCapture: AudioCapture, @unchecked Sendable {
    private enum Source {
        case named(String, bundleIDPrefix: String?)
        case pid(pid_t)
        case device(String)
        case system
    }

    public let buffer: PCMBuffer
    private let queue = DispatchQueue(label: "com.onone.visuals.audio.capture", qos: .userInitiated)
    private var monitor: DispatchSourceTimer?
    private var selection: (AudioInput, Source)?
    private var attemptedObject: AudioObjectID?
    private var session: HALCaptureSession?
    private var currentStatus: AudioCaptureStatus = .stopped

    public init(buffer: PCMBuffer = PCMBuffer()) { self.buffer = buffer }

    deinit {
        monitor?.cancel()
        session = nil
    }

    public var status: AudioCaptureStatus { queue.sync { currentStatus } }

    public var isSeratoRunning: Bool {
        Self.runningPID(named: AudioInput.serato.name, bundleIDPrefix: "com.serato.") != nil
    }

    /// The tap remains selectable while its application is closed.
    public func availableInputs() throws -> [AudioInput] {
        [AudioInput.serato, AudioInput.systemAudio] + (try HAL.inputDevices()).sorted { $0.name < $1.name }
    }

    public static func requestInputPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func start(input: AudioInput) throws {
        switch input.kind {
        case .processTap:
            if input.id == AudioInput.serato.id {
                try select(AudioInput.serato, source: .named(AudioInput.serato.name, bundleIDPrefix: "com.serato."))
            } else if input.id == AudioInput.systemAudio.id {
                try select(AudioInput.systemAudio, source: .system)
            } else if input.id.hasPrefix("pid:"), let pid = pid_t(input.id.dropFirst(4)), pid > 0 {
                try select(input, source: .pid(pid))
            } else {
                throw AudioCaptureError.invalidInput
            }
        case .device:
            try select(input, source: .device(input.id))
        }
    }

    public func start(processID pid: pid_t) throws { try start(input: .process(pid)) }

    public func start(applicationNamed name: String, bundleIDPrefix: String? = nil) throws {
        guard !name.isEmpty else { throw AudioCaptureError.invalidInput }
        let input = AudioInput(id: "app:\(bundleIDPrefix ?? ""):\(name)", name: name, kind: .processTap)
        try select(input, source: .named(name, bundleIDPrefix: bundleIDPrefix))
    }

    public func stop() {
        queue.sync {
            monitor?.cancel()
            monitor = nil
            selection = nil
            attemptedObject = nil
            session = nil
            currentStatus = .stopped
        }
    }

    private static func runningPID(named name: String, bundleIDPrefix: String?) -> pid_t? {
        NSWorkspace.shared.runningApplications.first { app in
            (app.localizedName == name || app.executableURL?.lastPathComponent == name)
                && (bundleIDPrefix.map { app.bundleIdentifier?.hasPrefix($0) == true } ?? true)
        }?.processIdentifier
    }

    private func select(_ input: AudioInput, source: Source) throws {
        try queue.sync {
            selection = (input, source)
            attemptedObject = nil
            session = nil
            currentStatus = .waiting(input)

            if monitor == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
                timer.setEventHandler { @Sendable [weak self] in self?.refresh() }
                monitor = timer
                timer.resume()
            }
            refresh()
            if case .failed(_, let error) = currentStatus { throw error }
        }
    }

    private func refresh() {
        guard let (input, source) = selection else { return }
        let object: AudioObjectID?
        switch source {
        case .named(let name, let prefix):
            object = Self.runningPID(named: name, bundleIDPrefix: prefix).flatMap { HAL.process(for: $0) }
        case .pid(let pid):
            object = HAL.process(for: pid)
        case .device(let uid):
            object = HAL.device(for: uid)
        case .system:
            object = AudioObjectID(kAudioObjectSystemObject)
        }
        guard let object else {
            attemptedObject = nil
            session = nil
            currentStatus = .waiting(input)
            return
        }
        // Also rebuild when the Mac's output moves (headphones plugged in, AirPods connecting) or the
        // audio format changes; otherwise the tap keeps listening to a device that no longer plays anything.
        let stale = session?.isStale ?? false
        guard attemptedObject != object || stale else { return }

        session = nil
        attemptedObject = object
        do {
            let session = try HALCaptureSession(object: object, isTap: input.kind == .processTap,
                                                global: input.id == AudioInput.systemAudio.id, buffer: buffer)
            self.session = session
            currentStatus = .running(input, sampleRate: session.sampleRate)
        } catch let error as AudioCaptureError {
            currentStatus = .failed(input, error)
        } catch {
            currentStatus = .failed(input, .coreAudio(kAudioHardwareUnspecifiedError))
        }
    }
}
