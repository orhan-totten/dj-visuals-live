import AppKit
import AVFoundation
import CoreImage
import Foundation
import Metal
import Observation
import OOAudio
import OOControl
import OOAssets
import OOCore
import OOOutput
import OORender
import OOSerato
import OOSim
import OOTempo
import UniformTypeIdentifiers

enum ShowBrowser: String, Identifiable {
    case scenes, presets, palettes
    var id: Self { self }
}

@MainActor @Observable
final class ShowSession: @preconcurrency ControlRouter {
    let device: any MTLDevice
    let blitter: OutputBlitter
    let exchange: RenderExchange
    let store: ShowStore

    var settings: ShowSettings
    var working: WorkingShow
    var banks: Banks
    var userPresets: [Preset]
    var media: [StoredAsset]
    var bindings: [MIDIBinding]
    var controller: LearnedController
    var pendingLearn: MIDITarget?
    var pendingControllerMessage: MIDIMessage?
    var controllerLearning = false
    var scope = SignalSnapshot()
    var health = RenderHealth()
    var cues = ShowCues()
    var browser: ShowBrowser?
    var performance = false
    var inspectorVisible = true
    var debugVisible = false
    var onboarding = false
    var settingsVisible = false
    /// Your palettes, saved in Palettes.json.
    var savedPalettes: [SavedPalette] = []
    /// The palette open in the palette editor, if any.
    var editingPalette: SavedPalette?
    /// The phone/iPad preset remote's server, while it is turned on.
    var remoteServer: PresetRemoteServer?
    var remoteState: PresetRemoteServer.State = .stopped
    var showProblems = false
    var restorePrompt = false
    var limiterReminder = false
    var problems: [String] = []
    var notice: String?
    var recording = false
    var finalizingRecording = false
    var connectedDisplays: [OutputDisplay] = []
    var outputConfigs: [OutputConfiguration] = []
    @ObservationIgnored private var started = false
    var activeOutputs: Set<String> = []
    var availableAudio: [AudioInput] = [SimulatorInput.source, SimulatorInput.none]
    var detectedSerato = false
    var trackA: SeratoTrack?
    var trackB: SeratoTrack?
    /// Now playing on channels 3 and 4 (four-channel mixers and controllers).
    var trackC: SeratoTrack?
    var trackD: SeratoTrack?
    var lockedParameters: Set<ParamID> = []
    /// Bundled controller profiles (OOSerato) and the one currently driving deck state.
    var controllerProfiles: [ControllerProfile] = []
    var activeProfile: ControllerProfile?
    var midiDevices: [String] = []
    var liveDeck: DeckID?
    var autoPilotQueued = false
    var trackRules = TrackRules()
    /// PostScript names of fonts imported into the library, registered for this app.
    var libraryFonts: [String] = []
    var lockAssets = false

    @ObservationIgnored private let assetLibrary: AppAssetLibrary?
    @ObservationIgnored private let audioCapture: (any AudioCapture)?
    /// Real-time analysis of captured PCM; nil when a test injects its own capture.
    @ObservationIgnored private var analysis: LiveAudioAnalysis?
    @ObservationIgnored private var serato: (any SeratoBridge)?
    /// Link → auto (kick-locked) → tap for real audio; the simulator keeps its own clock.
    @ObservationIgnored private let liveTempo: any TempoClock
    @ObservationIgnored private let simulatorClock: SimulatorClock
    @ObservationIgnored private var lastKick: SignalSample<SignalEvent>?
    private var tempo: any TempoClock {
        currentAudio == SimulatorInput.source.id ? simulatorClock : liveTempo
    }
    @ObservationIgnored private let simulator: SimulatorInput
    @ObservationIgnored private let signals = SignalBus()
    @ObservationIgnored private let recorder: MovieRecorder
    @ObservationIgnored private var renderer: ShowRenderer?
    @ObservationIgnored private var midi: MIDIInput?
    @ObservationIgnored private var outputs: OutputWindowController?
    @ObservationIgnored private var outputFrames: [String: OutputFrames] = [:]
    @ObservationIgnored private var drawableSizes: [String: CGSize] = [:]
    @ObservationIgnored private var textures: [AssetID: OutputFrame] = [:]
    @ObservationIgnored private var meshes: [AssetID: ObjectMesh] = [:]
    @ObservationIgnored private var loadingAssets: Set<AssetID> = []
    @ObservationIgnored private var players: [AssetID: MediaTexturePlayer] = [:]
    @ObservationIgnored private var layoutKey = ""
    @ObservationIgnored private var initialRestore: WorkingShow?
    @ObservationIgnored private var undo: [Look] = []
    @ObservationIgnored private var lastEscape: SignalTime?
    @ObservationIgnored private var lastRestart = SignalTime.now
    @ObservationIgnored private var lastWrite = SignalTime.now
    @ObservationIgnored private var lastMetadata = SignalTime(nanoseconds: 0)
    @ObservationIgnored private var listingAudio = false
    @ObservationIgnored private var requestingMicrophone = false
    @ObservationIgnored private var autoPilot = AutoPilot()
    @ObservationIgnored private var lastDrop: SignalSample<SignalEvent>?
    @ObservationIgnored private var appWatchers: [any NSObjectProtocol] = []
    @ObservationIgnored private var currentAudio: String?
    @ObservationIgnored private var recordingOutput: String?
    @ObservationIgnored private var controlScreenID: String?
    @ObservationIgnored private var midiValues: [MIDIAddress: Float] = [:]
    @ObservationIgnored private var controllerState = DeckState()
    @ObservationIgnored private var nrpn: [MIDIAddress: NRPNState] = [:]
    @ObservationIgnored private var takeAt: SignalTime?
    @ObservationIgnored private var heldGenerations: [String: UUID] = [:]

    init?(store: ShowStore = ShowStore(), audioCapture: (any AudioCapture)? = nil,
          tempoClock: (any TempoClock)? = nil, serato: (any SeratoBridge)? = nil) {
        guard let device = MTLCreateSystemDefaultDevice(), let blitter = try? OutputBlitter(device: device) else { return nil }
        self.device = device
        self.blitter = blitter
        self.store = store
        // Without an injected capture, use Core Audio (Serato process tap or an input device).
        let capturedPCM = audioCapture == nil ? PCMBuffer() : nil
        self.audioCapture = audioCapture ?? capturedPCM.map { CoreAudioCapture(buffer: $0) }
        self.serato = serato
        var loadingProblems: [String] = []
        func load<Value: Codable>(_ fallback: Value, _ path: String) -> Value {
            do { return try store.read(Value.self, from: path) ?? fallback }
            catch {
                loadingProblems.append("\(path) · \(error.localizedDescription)")
                return fallback
            }
        }
        savedPalettes = load([SavedPalette](), "Palettes.json")
        let loadedSettings = load(ShowSettings(), "Settings.json")
        settings = loadedSettings
        let previous = load(WorkingShow(look: ShowCatalog.factory[0].look), "WorkingShow.json")
        let startingShow = previous.isCleanShutdown ? previous : WorkingShow(look: ShowCatalog.factory[0].look)
        working = startingShow
        if !previous.isCleanShutdown {
            if FileManager.default.fileExists(atPath: store.root.appending(path: "WorkingShow.json").path(percentEncoded: false)) {
                initialRestore = previous
            }
        }
        banks = load(ShowCatalog.defaultBanks, "Banks.json")
        let library: AppAssetLibrary?
        do { library = try AppAssetLibrary(store: store) } catch {
            library = nil
            loadingProblems.append("Media library · \(error.localizedDescription)")
        }
        media = library?.all ?? []
        bindings = load([MIDIBinding](), "MIDI/Default.json")
        controller = load(LearnedController(), "Controllers/Learned.json")
        do { userPresets = try store.presets() }
        catch {
            userPresets = []
            loadingProblems.append("Presets · \(error.localizedDescription)")
        }
        problems = loadingProblems
        assetLibrary = library
        let fallbackClock = SimulatorClock()
        liveTempo = tempoClock ?? LiveTempoClock()
        simulatorClock = fallbackClock
        simulator = SimulatorInput(signals: signals, clock: fallbackClock)
        recorder = MovieRecorder(device: device)
        exchange = RenderExchange(state: RenderState(preview: startingShow.preview, program: startingShow.program, policy: loadedSettings.flashPolicy))
        renderer = ShowRenderer(device: device, blitter: blitter, exchange: exchange, signals: signals, recorder: recorder,
                                    frameRate: loadedSettings.frameRate)
        midi = MIDIInput(onMessage: { @Sendable [weak self] message in
            Task { @MainActor in self?.receiveMIDI(message) }
        }, onDevicesChanged: { @Sendable [weak self] in
            Task { @MainActor in
                self?.midi?.refreshSources()
                self?.applyControllerProfile()
            }
        })
        outputs = OutputWindowController(makeSurface: { [weak self] in self?.outputView($0) ?? NSView() })
        outputs?.onMovedToDisplay = { [weak self] from, to in self?.moveOutput(from: from, to: to) }
        outputs?.onFullscreenChanged = { [weak self] id, fullscreen in
            guard let self, let index = self.outputConfigs.firstIndex(where: { $0.id == id }) else { return }
            self.outputConfigs[index].fullscreen = fullscreen
            self.rememberLayout()
        }
        if let capturedPCM {
            analysis = LiveAudioAnalysis(buffer: capturedPCM, bus: signals, settings: analysisSettings)
        }
        if self.serato == nil {
            // Now-playing from Serato's history files. The bridge gets a private bus so its
            // deck model cannot overwrite the app's own controller state; track changes are forwarded.
            // The simulator's fake history sits beside the real one; it is empty unless `oosim` runs.
            let bridge = LiveSeratoBridge(bus: SignalBus(), roots: SessionTailer.defaultRoots + [SimulatorPaths.seratoRoot])
            bridge.onEvent = { [weak self] event in self?.receiveSerato(event) }
            bridge.startHistory()
            self.serato = bridge
        }
        // First choice when Serato DJ Pro is open: tap its audio directly.
        if settings.audioSource == SimulatorInput.source.id,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier?.hasPrefix("com.serato.") == true }) {
            settings.audioSource = "serato"
        }
        watchApplications()
        // Saved here rather than in the control window: closing that window quits the app, and its
        // views are gone by the time the app terminates, so a view-level hook never ran.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.autosave(cleanShutdown: true) }
        }
        // Screens and projectors come and go during a show: pick them up without a relaunch.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated {
                // Before start() the control screen is unknown, and start() reads the displays itself.
                guard let self, self.started else { return }
                self.refreshDisplays()
            }
        }
        controllerProfiles = (try? ControllerProfile.bundledProfiles()) ?? []
        if let rules = try? TrackRules.load(from: store.root.appending(path: "Rules.json")) { trackRules = rules }
        registerLibraryFonts()
        if settings.remoteEnabled { startRemote() }
        applyControllerProfile()
        configureAutoPilot()
        refreshInputs()
        configureAudio()
        publishShow()
        Task { [weak self] in
            guard let library = self?.assetLibrary else { return }
            let count = await library.migrateLegacy()
            guard count > 0, let self else { return }
            media = library.all
            notice = "Moved \(count) media files into the new library"
        }
    }

    private func receiveSerato(_ event: SignalSample<SeratoEvent>) {
        switch event.value {
        case .trackChanged(let deck, _):
            signals.publish(event: SignalSample(SignalEvent(.trackChanged, deck: deck), at: event.timestamp))
            // Without a controller there is no live-deck signal, so a newly loaded track is the cue.
            if activeProfile == nil { autoPilot.receive(.trackChanged, at: event.timestamp) }
        case .trackLive(let track):
            autoPilot.receive(.trackChanged, at: event.timestamp)
            applyTrackRules(for: track)
        case .liveDeckChanged(let deck):
            if liveDeck != deck { liveDeck = deck }
        default:
            break
        }
        publishDeckState()
        trackA = serato?.nowPlaying(on: .a)
        trackB = serato?.nowPlaying(on: .b)
        trackC = serato?.nowPlaying(on: .c)
        trackD = serato?.nowPlaying(on: .d)
    }

    // MARK: Controller profiles

    /// Picks the profile from settings: a profile ID, "learned", or "auto" (match a connected device name).
    func applyControllerProfile() {
        let names = MIDIInput.sourceNames()
        if names != midiDevices { midiDevices = names }
        let profile: ControllerProfile?
        switch settings.controllerProfile {
        case "learned": profile = nil
        case "auto": profile = controllerProfiles.first { profile in names.contains(where: profile.matches(deviceName:)) }
        case let id: profile = controllerProfiles.first { $0.id == id }
        }
        guard profile != activeProfile else { return }
        activeProfile = profile
        (serato as? LiveSeratoBridge)?.setControllerProfile(profile)
        if let profile { notice = "Controller · \(profile.name)" }
        publishDeckState()
    }

    func setControllerProfile(_ id: String) {
        settings.controllerProfile = id
        applyControllerProfile()
    }

    /// One deck-state source reaches the visuals: the profile's full deck model, or the learned faders.
    private func publishDeckState() {
        if activeProfile != nil, let bridge = serato as? LiveSeratoBridge {
            let state = bridge.model.state
            if liveDeck != state.liveDeck { liveDeck = state.liveDeck }
            signals.publish(decks: SignalSample(state, at: .now))
        } else {
            if liveDeck != controllerState.liveDeck { liveDeck = controllerState.liveDeck }
            signals.publish(decks: SignalSample(controllerState, at: .now))
        }
    }

    // MARK: Auto-pilot and track rules

    func configureAutoPilot() {
        autoPilot.mode = settings.autoPilot.mode
        autoPilot.pool = settings.autoPilot.pool
        autoPilot.energyAware = settings.autoPilot.energyAware
        autoPilotQueued = autoPilot.isQueued
    }

    func setAutoPilot(_ change: (inout AutoPilotSettings) -> Void) {
        change(&settings.autoPilot)
        configureAutoPilot()
    }

    private func tickAutomation(at now: SignalTime) {
        let tempo = scope.tempo?.value
        let hasBeat = tempo.map { $0.source != .unavailable } ?? false
        if hasBeat, let tempo, let bridge = serato as? LiveSeratoBridge { bridge.advance(toBeat: tempo.beat, at: now) }
        if let drop = signals.latestEvent(.drop, previous: lastDrop), drop.timestamp != lastDrop?.timestamp {
            if lastDrop != nil { autoPilot.receive(.drop, at: drop.timestamp) }
            lastDrop = drop
        }
        let fire = autoPilot.tick(at: now, bar: hasBeat ? tempo?.bar : nil, barPhase: hasBeat ? tempo?.barPhase : nil)
        if autoPilotQueued != autoPilot.isQueued { autoPilotQueued = autoPilot.isQueued }
        if fire { runAutoPilot() }
    }

    private func runAutoPilot() {
        var random = SystemRandomNumberGenerator()
        if case .shuffleScenes = autoPilot.pool {
            let utility: Set<String> = ["black", "solid", "strobe", "meters"]
            let needsMedia: Set<String> = ["canvas", "canvas-filter", "deck-split"]
            let scenes = ShowCatalog.scenes.filter { !utility.contains($0.id) && (!needsMedia.contains($0.id) || hasCanvas) }
            guard let scene = autoPilot.chooseScene(scenes, current: working.program.scene.sceneID, using: &random) else { return }
            var look = working.program
            let shared = Set((ShowCatalog.macros + ShowCatalog.fx).map(\.id))
            look.scene.sceneID = scene.id
            look.scene.mode = scene.modes.first
            look.scene.params = look.scene.params.filter { shared.contains($0.key) }
            look.scene.modSlots = look.scene.modSlots.filter { shared.contains($0.key) }
            if !lockAssets, let palette = shufflePalettes.randomElement(using: &random) { look.palette = palette }
            sendToProgram(look, label: scene.name)
        } else {
            let library = PresetLibrary(entries: presets.map { preset in
                let factory = ShowCatalog.factory.contains { $0.id == preset.id }
                return PresetEntry(preset, folder: factory ? "Factory" : "User", isFactory: factory)
            })
            var presetBanks = PresetBanks()
            for (slot, id) in banks.slots { presetBanks[slot: slot] = id }
            guard let id = autoPilot.choosePreset(library: library, banks: presetBanks, current: working.selectedPreset,
                                                  audio: scope.audio?.value, using: &random),
                  let preset = presets.first(where: { $0.id == id }) else { return }
            sendToProgram(applyingLocks(preset.look, over: working.program), label: preset.name)
        }
    }

    private var hasCanvas: Bool { working.program.scene.assets["source"] != nil }

    /// Automation changes what the room sees directly, with the normal Take morph; Preview is left alone.
    private func sendToProgram(_ look: Look, label: String) {
        working.program = look
        working.savedProgram = look
        if settings.liveEdit { working.preview = look }
        cues.panicAt = nil
        takeAt = .now
        notice = "Auto · \(label)"
        publishShow()
    }

    private func applyTrackRules(for track: SeratoTrack) {
        var random = SystemRandomNumberGenerator()
        for result in trackRules.evaluate(track) {
            switch result {
            case .loadPreset(let id):
                if let preset = presets.first(where: { $0.id == id }) {
                    sendToProgram(applyingLocks(preset.look, over: working.program), label: preset.name)
                }
            case .loadTaggedPreset(let tag):
                if let preset = presets.filter({ $0.tags.contains(tag) }).randomElement(using: &random) {
                    sendToProgram(applyingLocks(preset.look, over: working.program), label: preset.name)
                }
            case .setPool(let pool):
                setAutoPilot { $0.pool = pool }
            case .setCanvasSource(let asset):
                var look = working.program
                look.scene.assets["source"] = asset
                sendToProgram(look, label: track.title)
            }
        }
    }

    /// The live deck's track (or deck A's) as Serato reports it.
    func track(on deck: DeckID) -> SeratoTrack? {
        switch deck {
        case .a: trackA
        case .b: trackB
        case .c: trackC
        case .d: trackD
        }
    }

    /// The live channel's track, else whichever channel has one loaded.
    var liveTrack: SeratoTrack? {
        liveDeck.flatMap(track(on:)) ?? DeckID.allCases.lazy.compactMap(track(on:)).first
    }

    /// Writes a rule: when this title + artist goes live again, load the selected preset.
    func tagLiveTrackWithCurrentLook() {
        guard let track = liveTrack else { notice = "No track is playing"; return }
        guard let preset = working.selectedPreset else { notice = "Load or save a preset first"; return }
        if trackRules.tag(track, with: preset) {
            do {
                try trackRules.save(to: store.root.appending(path: "Rules.json"))
                notice = "Tagged \(track.title) → \(selectedPreset?.name ?? "look")"
            } catch { report("Rules · \(error.localizedDescription)") }
        }
    }

    func saveRules(_ rules: TrackRules) {
        do {
            try rules.save(to: store.root.appending(path: "Rules.json"))
            trackRules = rules
            notice = "Saved \(rules.rules.count) track rule\(rules.rules.count == 1 ? "" : "s")"
        } catch { report("Rules · \(error.localizedDescription)") }
    }

    /// `keepMedia` holds the current model, canvas, logos and text; by default only automatic changes keep them.
    func applyingLocks(_ new: Look, over old: Look, keepMedia: Bool? = nil) -> Look {
        var look = new
        for id in lockedParameters {
            look.scene.params[id] = old.scene.params[id]
            look.scene.modSlots[id] = old.scene.modSlots[id]
        }
        if keepMedia ?? lockAssets {
            look.scene.assets = old.scene.assets
            look.overlays = old.overlays
            if let oldLayer = old.layer { look.layer?.scene.assets = oldLayer.scene.assets }
        }
        return look
    }

    private var analysisSettings: AudioAnalysisSettings {
        AudioAnalysisSettings(automaticGain: settings.autoGain, buildBars: settings.phraseBars >= 16 ? 16 : 8,
                              sensitivity: min(2, max(0, settings.gain)))
    }

    var presets: [Preset] { ShowCatalog.factory + userPresets }
    var bank: Int { min(PresetBank.count - 1, max(0, working.bank)) }
    var selectedPreset: Preset? { presets.first { $0.id == working.selectedPreset } }
    var dirty: Bool { selectedPreset.map { $0.look != working.preview } ?? true }
    var selectedScene: SceneDescriptor {
        ShowCatalog.scenes.first { $0.id == working.preview.scene.sceneID } ?? ShowCatalog.scenes[0]
    }

    func start(controlWindow: NSWindow) {
        guard !started else { return }
        started = true
        controlWindow.tabbingMode = .disallowed
        controlScreenID = OutputWindowController.identifier(for: controlWindow.screen)
        refreshDisplays()
        onboarding = !settings.completedOnboarding
        restorePrompt = initialRestore != nil
        limiterReminder = settings.flashPolicy == .off
        if initialRestore == nil { autosave() }
    }

    func finishOnboarding() {
        settings.completedOnboarding = true
        onboarding = false
        autosave()
    }

    /// Asks macOS for microphone access now, so the prompt never appears mid-show.
    func requestMicrophoneAccess() {
        Task {
            let granted = await CoreAudioCapture.requestInputPermission()
            notice = granted ? "Microphone access allowed" : "Microphone access is off"
            if !granted { openAudioPrivacySettings() }
        }
    }

    func recover(_ restore: Bool) {
        if restore, let initialRestore { working = initialRestore }
        initialRestore = nil
        restorePrompt = false
        publishShow()
        autosave()
    }

    func autosave(cleanShutdown: Bool = false) {
        guard initialRestore == nil else { return }
        var snapshot = working
        snapshot.isCleanShutdown = cleanShutdown
        lastWrite = .now
        save(snapshot, to: "WorkingShow.json")
        save(settings, to: "Settings.json")
    }

    func refresh() {
        let now = SignalTime.now
        scope = signals.snapshot(previous: scope)
        if let live = liveTempo as? LiveTempoClock, let kick = signals.latestEvent(.kick, previous: lastKick),
           kick.timestamp != lastKick?.timestamp {
            lastKick = kick
            live.observe(kick)
        }
        if scope.tempo?.value != tempo.sample(at: now).value, !(tempo is SimulatorClock) {
            signals.publish(tempo: tempo.sample(at: now))
        }
        tickAutomation(at: now)
        let current = exchange.health.withLock { $0 }
        if current != health { health = current }
        if let error = current.error, !problems.contains(error) { report(error) }
        if now.seconds - (current.lastFrame ?? lastRestart).seconds > 0.5,
           now.seconds - lastRestart.seconds > 2 {
            lastRestart = now
            renderer?.stop()
            renderer = ShowRenderer(device: device, blitter: blitter, exchange: exchange, signals: signals, recorder: recorder,
                                    frameRate: settings.frameRate)
            report("Restarted the render worker after a stall. Outputs kept the last completed frame.")
        }
        if now.seconds - lastMetadata.seconds >= 1 {
            lastMetadata = now
            refreshInputs()
            updateRemoteCatalog()
        }
        if now.seconds - lastWrite.seconds >= 30 { autosave() }
    }

    func refreshInputs() {
        let a = serato?.nowPlaying(on: .a), b = serato?.nowPlaying(on: .b)
        let c = serato?.nowPlaying(on: .c), d = serato?.nowPlaying(on: .d)
        if a != trackA { trackA = a }
        if b != trackB { trackB = b }
        if c != trackC { trackC = c }
        if d != trackD { trackD = d }
        publishTextFields()
        // Listing Core Audio devices can take tens of milliseconds; keep it off the main thread.
        if let capture = audioCapture as? CoreAudioCapture {
            guard !listingAudio else { return }
            listingAudio = true
            Task.detached(priority: .utility) { [weak self] in
                let real = (try? capture.availableInputs()) ?? []
                await self?.applyInputs(real)
            }
        } else {
            applyInputs((try? audioCapture?.availableInputs()) ?? [])
        }
    }

    private func applyInputs(_ real: [AudioInput]) {
        listingAudio = false
        let list = [SimulatorInput.source, SimulatorInput.none] + real
        if list != availableAudio { availableAudio = list }
        if settings.audioSource != currentAudio { configureAudio() }
    }

    /// Serato detection from launch/quit notifications instead of scanning every running app each second.
    private func watchApplications() {
        func scan() -> Bool {
            NSWorkspace.shared.runningApplications.contains {
                $0.bundleIdentifier?.hasPrefix("com.serato.") == true && $0.localizedName == "Serato DJ Pro"
            }
        }
        detectedSerato = scan()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            appWatchers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let running = scan()
                    if running != self.detectedSerato { self.detectedSerato = running }
                }
            })
        }
    }

    func configureAudio() {
        if let selected = availableAudio.first(where: { $0.id == settings.audioSource }),
           selected.id != currentAudio {
            // Microphones and interfaces need the user's permission; without it Core Audio delivers silence.
            if selected.kind == .device {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .notDetermined:
                    guard !requestingMicrophone else { return }
                    requestingMicrophone = true
                    Task {
                        let granted = await CoreAudioCapture.requestInputPermission()
                        requestingMicrophone = false
                        if granted { configureAudio() } else { microphoneDenied() }
                    }
                    return
                case .denied, .restricted:
                    microphoneDenied()
                    return
                default:
                    break
                }
            }
            audioCapture?.stop()
            do {
                if selected.id != SimulatorInput.source.id && selected.id != SimulatorInput.none.id {
                    try audioCapture?.start(input: selected)
                }
                currentAudio = selected.id
            } catch {
                currentAudio = SimulatorInput.none.id
                settings.audioSource = SimulatorInput.none.id
                report("Audio capture · \(error.localizedDescription)")
            }
        }
        let simulated = currentAudio == SimulatorInput.source.id || currentAudio == SimulatorInput.none.id
        simulator.configure(enabled: currentAudio == SimulatorInput.source.id,
                            silent: currentAudio == SimulatorInput.none.id,
                            gain: settings.gain, autoGain: settings.autoGain)
        // Only one producer may publish audio features: the simulator or live analysis.
        if let analysis {
            analysis.settings = analysisSettings
            if simulated { analysis.stop() } else { analysis.start() }
        }
        simulatorClock.configure(phraseLength: settings.phraseBars, offset: settings.avOffset)
        (liveTempo as? LiveTempoClock)?.configure(phraseLength: settings.phraseBars,
                                                  offset: AVOffset(milliseconds: Int(settings.avOffset.rounded())))
    }

    /// Opens the privacy pane for the selected source: Microphone for devices, audio recording for the Serato tap.
    func openAudioPrivacySettings() {
        let pane = availableAudio.first(where: { $0.id == settings.audioSource })?.kind == .device
            ? "Privacy_Microphone" : "Privacy_AudioCapture"
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func microphoneDenied() {
        report("Microphone access is off for On One Visuals. Turn it on in System Settings › Privacy & Security › Microphone, then pick the input again.")
        settings.audioSource = currentAudio ?? SimulatorInput.source.id
        openAudioPrivacySettings()
    }

    func setParameter(_ parameter: ParamID, value: Float) {
        working.preview.scene.params[parameter] = .scalar(value)
        if settings.liveEdit { working.program = working.preview }
        publishShow()
    }

    /// Puts settings back to their defaults; with `reactions`, also removes their music reactions.
    func resetParameters(_ params: [Param], reactions: Bool = true) {
        editLook { look in
            for param in params {
                look.scene.params[param.id] = nil
                if reactions { look.scene.modSlots[param.id] = nil }
            }
        }
    }

    func isDefault(_ params: [Param], reactions: Bool = true) -> Bool {
        let scene = working.preview.scene
        return params.allSatisfy { param in
            abs(parameter(param) - param.default) < 0.0005 && (!reactions || (scene.modSlots[param.id] ?? []).isEmpty)
        }
    }

    func parameter(_ parameter: Param) -> Float {
        working.preview.scene.params[parameter.id]?.scalar ?? parameter.default
    }

    func editLook(_ change: (inout Look) -> Void) {
        let previous = working.preview
        change(&working.preview)
        guard previous != working.preview else { return }
        pushUndo(previous)
        if settings.liveEdit { working.program = working.preview }
        publishShow()
    }

    func setSlots(_ slots: [ModSlot], for parameter: ParamID) {
        editLook { $0.scene.modSlots[parameter] = Array(slots.prefix(4)) }
    }

    func selectScene(_ scene: SceneDescriptor) {
        editLook {
            $0.scene.sceneID = scene.id
            $0.scene.mode = scene.modes.first
        }
    }

    func selectBank(_ index: Int) { working.bank = min(PresetBank.count - 1, max(0, index)) }

    func preset(for pad: Int) -> Preset? {
        let slot = Banks.slot(bank: bank, pad: pad)
        return presets.first { $0.id == banks.slots[slot] }
    }

    func assign(_ preset: Preset?, to pad: Int) {
        let slot = Banks.slot(bank: bank, pad: pad)
        banks.slots[slot] = preset?.id
        save(banks, to: "Banks.json")
    }

    func load(_ preset: Preset) {
        // A preset you pick yourself always brings its own model, media, logos and text.
        editLook { look in look = applyingLocks(preset.look, over: look, keepMedia: false) }
        working.selectedPreset = preset.id
    }

    /// 1 (calm) to 5 (peak time); auto-pilot's energy matching picks presets by it.
    func setEnergy(_ preset: Preset, to rating: Int?) {
        guard let index = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        var updated = userPresets[index]
        updated.energyRating = rating.map { min(5, max(1, $0)) }
        do {
            try store.save(updated)
            userPresets[index] = updated
        } catch { report(error.localizedDescription) }
    }

    func savePreset(name: String, updating: Bool, energy: Int? = nil) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var preset = (updating ? userPresets.first { $0.id == working.selectedPreset } : nil)
            ?? Preset(name: clean, look: working.preview)
        preset.name = clean
        preset.look = working.preview
        if let energy { preset.energyRating = min(5, max(1, energy)) }
        if let frame = exchange.preview.current() {
            let thumbID = preset.id.uuidString
            preset.thumbnailID = thumbID
            let url = store.snapshotsDirectory.appending(path: thumbID + ".png")
            writeStill(frame, to: url)
        }
        do {
            try store.save(preset)
            if let index = userPresets.firstIndex(where: { $0.id == preset.id }) { userPresets[index] = preset }
            else { userPresets.append(preset) }
            working.selectedPreset = preset.id
            notice = "Saved \(preset.name)"
        } catch { report(error.localizedDescription) }
    }

    func isUserPreset(_ preset: Preset) -> Bool { userPresets.contains { $0.id == preset.id } }

    func renamePreset(_ preset: Preset, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        var updated = userPresets[index]
        updated.name = clean
        do {
            try store.save(updated)
            userPresets[index] = updated
        } catch { report(error.localizedDescription) }
    }

    /// Writes the Preview look into an existing user preset.
    func overwritePreset(_ preset: Preset) {
        working.selectedPreset = preset.id
        savePreset(name: preset.name, updating: true)
    }

    func deletePreset(_ preset: Preset) {
        guard let index = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        do {
            try store.delete(preset)
            userPresets.remove(at: index)
            for (slot, id) in banks.slots where id == preset.id { banks.slots[slot] = nil }
            save(banks, to: "Banks.json")
            if working.selectedPreset == preset.id { working.selectedPreset = nil }
            notice = "Deleted \(preset.name)"
        } catch { report(error.localizedDescription) }
    }

    func favourite(_ preset: Preset) {
        guard let index = userPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        var updated = userPresets[index]
        updated.isFavourite.toggle()
        do {
            try store.save(updated)
            userPresets[index] = updated
        } catch { report(error.localizedDescription) }
    }

    private func pushUndo(_ look: Look) {
        undo.append(look)
        if undo.count > 20 { undo.removeFirst() }
    }

    /// The look's asset slot for the Object scene's 3D model.
    nonisolated static let modelSlot = "model"

    /// What the import panels accept: photos, videos, image-sequence folders and 3D models.
    static let importTypes: [UTType] = [.image, .movie, .folder, .font]
        + ModelGeometry.extensions.sorted().compactMap { UTType(filenameExtension: $0) }

    func useAsset(_ media: StoredAsset, asEmblem: Bool? = nil) {
        if media.record.kind == .model && asEmblem != true { return useModel(media) }
        let emblem = asEmblem ?? media.hasAlpha
        editLook { look in
            if emblem {
                guard !look.overlays.contains(where: { $0.kind == .emblem && $0.assetID == media.id }) else { return }
                if look.overlays.filter({ $0.kind == .emblem }).count >= 4,
                   let first = look.overlays.firstIndex(where: { $0.kind == .emblem }) {
                    look.overlays.remove(at: first)
                }
                look.overlays.append(Look.Overlay(kind: .emblem, assetID: media.id))
            } else {
                look.scene.sceneID = "canvas"
                look.scene.mode = "clean"
                look.scene.assets["source"] = media.id
                if !media.record.palette.isEmpty { look.palette = media.record.palette }
            }
        }
    }

    /// Shows the model in the Object scene, keeping the current style if Object is already on.
    func useModel(_ media: StoredAsset) {
        editLook { look in
            if look.scene.sceneID != ObjectScene.descriptor.id {
                look.scene.sceneID = ObjectScene.descriptor.id
                look.scene.mode = ObjectScene.descriptor.modes.first
            }
            look.scene.assets[Self.modelSlot] = media.id
            if !media.record.palette.isEmpty { look.palette = media.record.palette }
        }
    }

    /// Takes the model off; the Object scene goes back to its built-in shape.
    func clearModel() {
        editLook { $0.scene.assets[Self.modelSlot] = nil }
    }

    func thumbnail(for asset: StoredAsset) -> URL? { assetLibrary?.thumbnail(for: asset) }

    // MARK: Media in the look

    /// Whether the Preview look shows this asset as its canvas or an emblem.
    func isUsed(_ asset: StoredAsset) -> Bool {
        let look = working.preview
        return look.scene.assets.values.contains(asset.id) || look.layer?.scene.assets.values.contains(asset.id) == true
            || look.overlays.contains { $0.assetID == asset.id }
    }

    func asset(id: AssetID?) -> StoredAsset? { id.flatMap { id in media.first { $0.id == id } } }

    func removeOverlay(at index: Int) {
        editLook { look in
            guard look.overlays.indices.contains(index) else { return }
            look.overlays.remove(at: index)
        }
    }

    func setOverlay(_ index: Int, _ parameter: ParamID, to value: Float) {
        editLook { look in
            guard look.overlays.indices.contains(index) else { return }
            look.overlays[index].params[parameter] = .scalar(value)
        }
    }

    // MARK: Text layers

    var textLayerCount: Int { working.preview.overlays.filter { $0.kind == .text }.count }

    /// Adds a text layer to Preview. New layers stack downwards from the centre so they do not overlap.
    func addText(_ text: String = "ON ONE", font: String? = nil) {
        guard textLayerCount < TextKeys.maximumLayers else {
            notice = "A look can hold \(TextKeys.maximumLayers) text layers."
            return
        }
        let y: [Float] = [0.5, 0.78, 0.22, 0.9]
        editLook { look in
            let count = look.overlays.filter { $0.kind == .text }.count
            look.overlays.append(Look.Overlay(kind: .text, text: text, params: [
                TextKeys.y: .scalar(y[min(count, y.count - 1)]),
                TextKeys.font: .choice(font ?? TextStyle.defaultFont),
                TextKeys.motion: .choice(TextMotion.steady.rawValue),
                TextKeys.entrance: .choice(TextEntrance.spring.rawValue),
            ]))
        }
    }

    func setOverlayText(_ index: Int, to text: String) {
        editLook { look in
            guard look.overlays.indices.contains(index) else { return }
            look.overlays[index].text = text
            let count = TextKeys.lines(text).count
            if count > 0, Int(look.overlays[index].params[TextKeys.line]?.scalar ?? 0) >= count {
                look.overlays[index].params[TextKeys.line] = .scalar(0)
            }
        }
    }

    func setOverlay(_ index: Int, _ parameter: ParamID, choice: String) {
        editLook { look in
            guard look.overlays.indices.contains(index) else { return }
            look.overlays[index].params[parameter] = .choice(choice)
        }
    }

    func setOverlay(_ index: Int, _ parameter: ParamID, toggle: Bool) {
        editLook { look in
            guard look.overlays.indices.contains(index) else { return }
            look.overlays[index].params[parameter] = .toggle(toggle)
        }
    }

    /// Shows the line at `line` in a text layer now.
    func showLine(_ line: Int, of index: Int) {
        setOverlay(index, TextKeys.line, to: Float(line))
    }

    /// Imported fonts become drawable by this app only; other apps never see them.
    func registerLibraryFonts() {
        guard let assetLibrary else { return }
        var names: [String] = []
        for asset in media where asset.record.kind == .font {
            guard let url = try? assetLibrary.managed.mediaURL(for: asset.record) else { continue }
            names += TextFonts.register(url)
        }
        libraryFonts = Array(Set(names)).sorted()
    }

    /// The first face in an imported font file.
    func fontFace(of asset: StoredAsset) -> String? {
        guard asset.record.kind == .font, let url = try? assetLibrary?.managed.mediaURL(for: asset.record) else { return nil }
        return FontFile.faces(at: url).first
    }

    /// Puts an imported font on the first text layer in Preview, or adds a layer in it.
    func useFont(_ asset: StoredAsset) {
        guard let face = fontFace(of: asset) else { return report("\(asset.record.name) has no font this Mac can draw.") }
        if let index = working.preview.overlays.firstIndex(where: { $0.kind == .text }) {
            setOverlay(index, TextKeys.font, choice: face)
        } else {
            addText(font: face)
        }
    }

    /// Fills `{artist}`, `{time}` and the other text fields the renderer reads.
    private func publishTextFields() {
        var fields: [String: String] = [:]
        let track = liveTrack
        fields["artist"] = track?.artist ?? ""
        fields["title"] = track?.title ?? ""
        fields["track"] = [track?.artist, track?.title].compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " – ")
        if let bpm = scope.tempo?.value.bpm, bpm > 0, scope.tempo?.value.source != .unavailable {
            fields["bpm"] = String(Int(bpm.rounded()))
        } else {
            fields["bpm"] = ""
        }
        fields["time"] = Date.now.formatted(date: .omitted, time: .shortened)
        let published = fields
        exchange.textFields.withLock { if $0 != published { $0 = published } }
    }

    /// Takes the photo or video off the canvas; a media-only scene falls back to an audio scene.
    func clearCanvas() {
        editLook { look in
            look.scene.assets["source"] = nil
            if ["canvas", "canvas-filter", "deck-split"].contains(look.scene.sceneID) {
                look.scene.sceneID = "smoke"
                look.scene.mode = ShowCatalog.scenes.first { $0.id == "smoke" }?.modes.first
            }
        }
    }

    /// Removes the asset from Preview, Program and the library, deleting the copy the app made.
    func deleteAsset(_ asset: StoredAsset) {
        let strip = { (look: inout Look) in
            look.overlays.removeAll { $0.assetID == asset.id }
            for (key, id) in look.scene.assets where id == asset.id { look.scene.assets[key] = nil }
            if let layer = look.layer {
                for (key, id) in layer.scene.assets where id == asset.id { look.layer?.scene.assets[key] = nil }
            }
        }
        editLook(strip)
        if !settings.liveEdit {
            strip(&working.program)
            working.savedProgram = working.program
        }
        do {
            try assetLibrary?.remove(asset)
            media = assetLibrary?.all ?? []
            publishShow()
            notice = "Deleted \(asset.record.name)"
        } catch { report("\(asset.record.name) · \(error.localizedDescription)") }
    }

    func importFiles(_ urls: [URL], useImmediately: Bool = true) {
        Task {
            for url in urls {
                do {
                    guard let assetLibrary else { throw ShowStoreError.invalidMedia }
                    let record = try await assetLibrary.importAsset(at: url)
                    media = assetLibrary.all
                    if record.kind == .font { registerLibraryFonts() }
                    if useImmediately, let asset = media.first(where: { $0.id == record.id }) {
                        if record.kind == .font {
                            useFont(asset)
                        } else if record.dropDestination != nil || record.kind == .model {
                            useAsset(asset)
                        }
                    }
                    notice = "Imported \(record.name)"
                } catch { report("\(url.lastPathComponent) · \(error.localizedDescription)") }
            }
        }
    }

    func publishShow() {
        let targets = outputConfigs.compactMap { config -> OutputTarget? in
            guard activeOutputs.contains(config.id), let frames = outputFrames[config.id] else { return nil }
            let display = connectedDisplays.first { $0.id == config.id }
            let size = config.resolution.size(window: drawableSizes[config.id] ?? display?.pixels ?? .zero,
                                              customWidth: config.customWidth, customHeight: config.customHeight)
            return OutputTarget(configuration: config, size: size, frames: frames)
        }
        let state = RenderState(preview: working.preview, program: working.program, cues: cues,
                                policy: settings.flashPolicy, takeAt: takeAt, takeSeconds: settings.morphSeconds,
                                assets: textures, players: players, meshes: meshes, outputs: targets, recording: recording,
                                recordingOutput: recordingOutput)
        exchange.state.withLock { $0 = state }
        let looks = [working.preview, working.program]
        for look in looks {
            var ids = Set(look.scene.assets.values)
            if let layer = look.layer { ids.formUnion(layer.scene.assets.values) }
            ids.formUnion(look.overlays.compactMap(\.assetID))
            for id in ids where textures[id] == nil && players[id] == nil && meshes[id] == nil
                && !loadingAssets.contains(id) {
                guard let assetLibrary, let asset = media.first(where: { $0.id == id }),
                      asset.record.kind == .image || asset.record.kind == .model || asset.isMoving else { continue }
                loadingAssets.insert(id)
                Task {
                    do {
                        if let mesh = try await assetLibrary.mesh(for: asset, device: device) {
                            meshes[id] = mesh
                            publishShow()
                        } else if let player = try await assetLibrary.player(for: asset, device: device) {
                            players[id] = player
                            publishShow()
                        } else if let texture = try await assetLibrary.texture(for: asset, device: device) {
                            textures[id] = texture
                            publishShow()
                        }
                    } catch { report("\(asset.record.name) · \(error.localizedDescription)") }
                }
            }
        }
    }

    func report(_ message: String) {
        if problems.last != message { problems.append(message) }
        notice = message
    }

    func save<Value: Codable>(_ value: Value, to file: String) {
        do { try store.write(value, to: file) }
        catch { report("\(file) · \(error.localizedDescription)") }
    }
}

extension ShowSession {
    func dispatch(_ action: Action, phase: ActionPhase, at time: SignalTime) {
        perform(action, phase: phase, at: time)
    }

    func perform(_ action: Action, phase: ActionPhase = .triggered, at time: SignalTime = .now) {
        if ShowCatalog.momentary(action) {
            if phase == .triggered {
                let key = ShowCatalog.label(action)
                let generation = UUID()
                heldGenerations[key] = generation
                setMomentary(action, true)
                Task {
                    try? await Task.sleep(for: .milliseconds(180))
                    if heldGenerations[key] == generation {
                        heldGenerations[key] = nil
                        setMomentary(action, false)
                    }
                }
            } else {
                setMomentary(action, phase == .pressed)
            }
            return
        }
        guard phase != .released else { return }
        switch action {
        case .blackout:
            cues.blackout.toggle()
            publishShow()
        case .freezeFrame:
            cues.freeze.toggle()
            publishShow()
        case .drop:
            cues.dropAt = time
            signals.publish(event: SignalSample(SignalEvent(.drop), at: time))
            publishShow()
        case .takePreview:
            working.program = working.preview
            working.savedProgram = selectedPreset?.look ?? working.preview
            cues.panicAt = nil
            takeAt = time
            publishShow()
        case .panic:
            heldGenerations.removeAll()
            cues = ShowCues(panicAt: time)
            working.program = working.savedProgram
            takeAt = nil
            browser = nil
            pendingLearn = nil
            notice = "Panic · Restoring Program"
            publishShow()
        case .tapTempo: tempo.tap(at: time)
        case .downbeatReset: tempo.resetDownbeat(at: time)
        case .pad(let index):
            if let preset = preset(for: index) { load(preset) }
            else { notice = "Pad \(index) is empty" }
        case .previousScene, .nextScene:
            let scenes = ShowCatalog.scenes
            let index = scenes.firstIndex(where: { $0.id == selectedScene.id }) ?? 0
            let direction = action == .nextScene ? 1 : -1
            selectScene(scenes[(index + direction + scenes.count) % scenes.count])
        case .nextLook, .previousLook:
            let available = (1...PresetBank.padsPerBank).compactMap { preset(for: $0) }
            guard !available.isEmpty else { return }
            let current = available.firstIndex { $0.id == working.selectedPreset }
            let direction = action == .nextLook ? 1 : -1
            load(available[((current ?? (direction == 1 ? -1 : 0)) + direction + available.count) % available.count])
        case .showSceneBrowser: toggleBrowser(.scenes)
        case .showPresetBrowser: toggleBrowser(.presets)
        case .showPalette: toggleBrowser(.palettes)
        case .toggleInspector: inspectorVisible.toggle()
        case .toggleOutput: toggleOutput()
        case .toggleDebugOverlay: debugVisible.toggle()
        case .togglePerformanceMode: performance.toggle()
        case .toggleRecording: toggleRecording()
        case .saveStill: saveProgramStill()
        case .shuffle:
            let other = ShowCatalog.scenes.filter { $0.id != selectedScene.id && $0.id != "black" }
            editLook { look in
                if let scene = other.randomElement() {
                    look.scene.sceneID = scene.id
                    look.scene.mode = scene.modes.first
                }
                if let palette = shufflePalettes.randomElement() { look.palette = palette }
            }
        case .rollScene:
            let scene = selectedScene
            editLook { look in
                look.scene.mode = scene.modes.randomElement()
                for param in scene.params where !lockedParameters.contains(param.id) {
                    look.scene.params[param.id] = .scalar(.random(in: param.min...param.max))
                }
            }
        case .rollLook:
            editLook { look in
                for param in ShowCatalog.macros where !lockedParameters.contains(param.id) {
                    look.scene.params[param.id] = .scalar(.random(in: param.min...param.max))
                }
                if let palette = shufflePalettes.randomElement() { look.palette = palette }
            }
        case .swapAB:
            editLook { look in
                guard var layer = look.layer else { return }
                swap(&look.scene, &layer.scene)
                look.layer = layer
            }
        case .undoLook:
            if let previous = undo.popLast() {
                working.preview = previous
                if settings.liveEdit { working.program = previous }
                publishShow()
            }
        case .nextCamera:
            notice = "Camera capture becomes available with the media engine."
        case .previousTextLine, .nextTextLine:
            // Steps every text layer that has more than one line; with live edit off it steps Program
            // as well, because changing a caption is a show action, not an edit.
            let direction = action == .nextTextLine ? 1 : -1
            func step(_ look: inout Look) {
                for index in look.overlays.indices where look.overlays[index].kind == .text {
                    let count = TextKeys.lines(look.overlays[index].text).count
                    guard count > 1 else { continue }
                    let old = Int(look.overlays[index].params[TextKeys.line]?.scalar ?? 0)
                    look.overlays[index].params[TextKeys.line] = .scalar(Float(((old + direction) % count + count) % count))
                }
            }
            step(&working.preview)
            step(&working.program)
            publishShow()
        case .closeBrowserOrCard:
            if lastEscape.map({ time.seconds - $0.seconds < 0.42 }) == true {
                lastEscape = nil
                perform(.panic, at: time)
            } else {
                lastEscape = time
                if pendingLearn != nil { pendingLearn = nil }
                else { browser = nil }
            }
        case .strobe, .flashWhite, .logoFlash, .kickBoost, .invert:
            break
        }
    }

    func isActive(_ action: Action) -> Bool {
        switch action {
        case .blackout: cues.blackout
        case .freezeFrame: cues.freeze
        case .strobe: cues.strobe
        case .flashWhite: cues.flash
        case .logoFlash: cues.logo
        case .kickBoost: cues.kickBoost
        case .invert: cues.invert
        default: false
        }
    }

    func releaseMomentaries() {
        heldGenerations.removeAll()
        cues.strobe = false
        cues.flash = false
        cues.logo = false
        cues.invert = false
        cues.kickBoost = false
        publishShow()
    }

    private func setMomentary(_ action: Action, _ active: Bool) {
        switch action {
        case .strobe: cues.strobe = active
        case .flashWhite: cues.flash = active
        case .logoFlash: cues.logo = active
        case .kickBoost: cues.kickBoost = active
        case .invert: cues.invert = active
        default: return
        }
        publishShow()
    }

    private func toggleBrowser(_ value: ShowBrowser) { browser = browser == value ? nil : value }

    func beginMIDILearn(for action: Action) { pendingLearn = .action(action) }
    func beginMIDILearn(for parameter: ParamID) { pendingLearn = .parameter(parameter) }

    func binding(for target: MIDITarget) -> MIDIBinding? { bindings.first { $0.target == target } }

    func setCentred(_ centred: Bool, for target: MIDITarget) {
        guard let index = bindings.firstIndex(where: { $0.target == target }) else { return }
        bindings[index].centred = centred
        save(bindings, to: "MIDI/Default.json")
    }

    func setTakeover(_ takeover: MIDIBinding.Takeover, for target: MIDITarget) {
        guard let index = bindings.firstIndex(where: { $0.target == target }) else { return }
        bindings[index].takeover = takeover
        save(bindings, to: "MIDI/Default.json")
    }

    func clearLearn(_ target: MIDITarget) {
        bindings.removeAll { $0.target == target }
        save(bindings, to: "MIDI/Default.json")
    }

    private struct NRPNState {
        var parameterMSB: UInt16?
        var parameterLSB: UInt16?
        var valueMSB: UInt16 = 0
    }

    private func receiveMIDI(_ original: MIDIMessage) {
        serato?.consumeControllerMessage(original.bytes, at: .now)
        if activeProfile != nil { publishDeckState() }
        guard let message = decodeNRPN(original) else { return }
        if controllerLearning, message.address.kind == .cc { pendingControllerMessage = message }
        if message.address.kind == .cc {
            let address = message.address
            exchange.controllers.withLock {
                $0["midi.\(address.channel).\(address.number).\(address.device)"] = min(1, Float(message.value) / 127)
            }
        }
        updateLearnedController(with: message)
        if let target = pendingLearn {
            let valid: Bool
            switch target {
            case .action: valid = message.value > 0
            case .parameter: valid = message.address.kind != .note && message.address.kind != .program
            }
            if valid {
                bindings.removeAll { $0.target == target || $0.address == message.address }
                var learned = MIDIBinding(address: message.address, target: target)
                // The MC7000's knobs and faders read 12 o'clock as "no change".
                learned.centred = activeProfile?.id == "mc7000" && message.address.kind != .note
                bindings.append(learned)
                pendingLearn = nil
                save(bindings, to: "MIDI/Default.json")
                notice = "Learned \(message.address.label)"
                return
            }
        }
        let old = midiValues.updateValue(message.normalized, forKey: message.address)
        if let binding = bindings.first(where: { $0.address == message.address }) {
            switch binding.target {
            case .action(let action):
                if message.address.kind == .program { perform(action); return }
                let threshold: Float = message.address.kind == .note ? 0 : 64.0 / 127
                let active = message.normalized > threshold
                if active != ((old ?? 0) > threshold) { perform(action, phase: active ? .pressed : .released) }
            case .parameter(let id):
                guard let param = (ShowCatalog.macros + selectedScene.params + ShowCatalog.fx).first(where: { $0.id == id }) else {
                    return
                }
                let width = param.max - param.min
                let current = parameter(param)
                func position(_ normalized: Float) -> Float {
                    binding.value(at: normalized, min: param.min, max: param.max, default: param.default)
                }
                let result: Float
                switch binding.takeover {
                case .jump: result = position(message.normalized)
                case .scale: result = current + position(message.normalized) - position(old ?? message.normalized)
                case .relative:
                    let value = Int(message.value)
                    let delta = value == 64 ? 0 : value < 64 ? value : value - 128
                    result = current + Float(delta) / 127 * width
                case .pickup:
                    let previous = position(old ?? message.normalized), next = position(message.normalized)
                    guard abs(next - current) < 0.025 * width || (previous - current) * (next - current) <= 0 else { return }
                    result = next
                }
                setParameter(id, value: param.clamped(result))
            }
        } else if message.address.kind == .program, Int(message.address.channel) + 1 == settings.programChangeChannel {
            let number = Int(message.address.number)
            let slot = number == 0 ? PresetBank.slotCount : number
            if let preset = presets.first(where: { $0.id == banks.slots[slot] }) {
                selectBank((slot - 1) / PresetBank.padsPerBank)
                load(preset)
            }
        }
    }

    private func decodeNRPN(_ message: MIDIMessage) -> MIDIMessage? {
        guard message.address.kind == .cc else { return message }
        var key = message.address
        key.number = 0
        var selection = nrpn[key] ?? NRPNState()
        let number = message.address.number
        switch number {
        case 99: selection.parameterMSB = message.value; selection.parameterLSB = nil
        case 98: selection.parameterLSB = message.value
        case 100, 101: nrpn[key] = nil; return message
        case 6, 38:
            guard let high = selection.parameterMSB, let low = selection.parameterLSB else { return message }
            if number == 6 { selection.valueMSB = message.value }
            nrpn[key] = selection
            key.kind = .nrpn
            key.number = (high << 7) | low
            return MIDIMessage(address: key, value: (selection.valueMSB << 7) | (number == 38 ? message.value : 0))
        default: return message
        }
        nrpn[key] = selection
        return nil
    }

    func saveController() {
        save(controller, to: "Controllers/Learned.json")
        controllerLearning = false
        pendingControllerMessage = nil
    }

    private func updateLearnedController(with message: MIDIMessage) {
        if let crossfader = controller.crossfader, crossfader.address == message.address {
            controllerState.crossfader = crossfader.position(for: message)
        } else if let deck = controller.deckA, deck.address == message.address {
            controllerState.a.fader = deck.position(for: message)
        } else if let deck = controller.deckB, deck.address == message.address {
            controllerState.b.fader = deck.position(for: message)
        } else {
            return
        }
        let a = controllerState.a.fader * sqrt(1 - controllerState.crossfader)
        let b = controllerState.b.fader * sqrt(controllerState.crossfader)
        controllerState.a.isPlaying = a > 0.02
        controllerState.b.isPlaying = b > 0.02
        controllerState.liveDeck = a + b < 0.02 ? nil : a >= b ? .a : .b
        controllerState.transitionActive = a > 0.02 && b > 0.02
        controllerState.mixPosition = a + b > 0.02 ? b / (a + b) : controllerState.crossfader
        if activeProfile == nil { publishDeckState() }
    }
}

extension ShowSession {
    func refreshDisplays() {
        let displays = OutputWindowController.displays
        let key = displays.map(\.id).sorted().joined(separator: "|")
        let previouslyConnected = Set(connectedDisplays.map(\.id))
        connectedDisplays = displays
        guard !key.isEmpty, key != layoutKey else { return }
        let hadLayout = !layoutKey.isEmpty
        layoutKey = key
        outputs?.closeDisconnectedOutputs()
        let existing = settings.layouts[key]
        outputConfigs = displays.enumerated().map { index, display in
            existing?.outputs.first { $0.id == display.id }
                ?? outputConfigs.first { $0.id == display.id }
                ?? {
                    // Any screen but the one the controls are on is for the audience: fill it.
                    var config = OutputConfiguration(displayID: display.id, name: index == 0 ? "Main" : display.name)
                    config.fullscreen = display.id != controlScreenID
                    return config
                }()
        }
        if let existing {
            activeOutputs = existing.active
        } else if hadLayout {
            activeOutputs.formIntersection(displays.map(\.id))
            // A screen or projector was just plugged in and the output is only a window beside the
            // controls: send it to the new screen, full screen.
            let added = displays.map(\.id).filter { !previouslyConnected.contains($0) && $0 != controlScreenID }
            let onlyBesideControls = activeOutputs.allSatisfy { id in
                id == controlScreenID && outputConfigs.first { $0.id == id }?.fullscreen != true
            }
            if let newScreen = added.first, onlyBesideControls,
               let index = outputConfigs.firstIndex(where: { $0.id == newScreen }) {
                outputConfigs[index].fullscreen = true
                activeOutputs = [newScreen]
                notice = "Output moved to \(displays.first { $0.id == newScreen }?.name ?? "the new screen")"
            }
        } else if let initial = OutputWindowController.defaultConfiguration(
            controlScreen: NSScreen.screens.first { OutputWindowController.identifier(for: $0) == controlScreenID }
        ) {
            activeOutputs = [initial.id]
            if let index = outputConfigs.firstIndex(where: { $0.id == initial.id }) {
                outputConfigs[index].fullscreen = initial.fullscreen
                if index != 0 { outputConfigs[index].name = displays[index].name }
            }
        }
        reconcileOutputs()
    }

    func toggleOutput() {
        if activeOutputs.isEmpty {
            if let saved = outputConfigs.first(where: { $0.id != controlScreenID }) ?? outputConfigs.first {
                activeOutputs = [saved.id]
            }
        } else {
            activeOutputs.removeAll()
        }
        reconcileOutputs()
    }

    func setFrameRate(_ rate: Int) {
        settings.frameRate = rate
        renderer?.setFrameRate(rate)
        autosave()
    }

    func setOutput(_ enabled: Bool, id: String) {
        if enabled { activeOutputs.insert(id) }
        else { activeOutputs.remove(id) }
        reconcileOutputs()
    }

    func updateOutput(_ config: OutputConfiguration) {
        guard let index = outputConfigs.firstIndex(where: { $0.id == config.id }) else { return }
        outputConfigs[index] = config
        reconcileOutputs()
    }

    /// A windowed output was dragged onto another screen: show it there, full screen, with the same
    /// settings (what it shows, aspect, resolution).
    func moveOutput(from: String, to: String) {
        guard let source = outputConfigs.first(where: { $0.id == from }),
              let index = outputConfigs.firstIndex(where: { $0.id == to }) else { return }
        var moved = OutputConfiguration(displayID: to, name: outputConfigs[index].name)
        moved.resolution = source.resolution
        moved.customWidth = source.customWidth
        moved.customHeight = source.customHeight
        moved.aspect = source.aspect
        moved.assignment = source.assignment
        moved.syphon = source.syphon
        moved.fullscreen = true
        outputConfigs[index] = moved
        activeOutputs.remove(from)
        activeOutputs.insert(to)
        notice = "Output moved to \(moved.name)"
        reconcileOutputs()
    }

    func identifyOutput(_ id: String) {
        if !activeOutputs.contains(id) { setOutput(true, id: id) }
        outputs?.identify(displayID: id)
    }

    private func reconcileOutputs() {
        activeOutputs.formIntersection(connectedDisplays.map(\.id))
        if let outputs {
            for id in outputs.activeDisplayIDs.subtracting(activeOutputs) { outputs.close(displayID: id) }
            for config in outputConfigs where activeOutputs.contains(config.id) { outputs.show(config) }
        }
        outputFrames = outputFrames.filter { activeOutputs.contains($0.key) }
        drawableSizes = drawableSizes.filter { activeOutputs.contains($0.key) }
        rememberLayout()
        publishShow()
    }

    private func outputView(_ config: OutputConfiguration) -> NSView {
        let frames = OutputFrames()
        outputFrames[config.id] = frames
        let surface = FrameDisplayView(device: device, frames: frames, blitter: blitter, aspect: .fit)
        surface.onDrawableSizeChanged = { [weak self] size in
            self?.drawableSizes[config.id] = size
            self?.publishShow()
        }
        return surface
    }

    private func rememberLayout() {
        guard !layoutKey.isEmpty else { return }
        settings.layouts[layoutKey] = DisplayLayout(outputs: outputConfigs, active: activeOutputs)
        save(settings, to: "Settings.json")
    }

    func toggleRecording() {
        guard !finalizingRecording else { return }
        if recording {
            recording = false
            finalizingRecording = true
            publishShow()
            (audioCapture as? any CapturedAudioSource)?.setPCMHandler(nil)
            Task {
                defer { finalizingRecording = false }
                do { try await recorder.stop(); notice = "Recording saved" }
                catch { report(error.localizedDescription) }
            }
            return
        }
        let wanted = settings.recordingDisplay
        let state = exchange.state.withLock { $0 }
        let target = state.outputs.first { $0.configuration.id == wanted }
        if wanted != nil && target == nil {
            report("Enable the recording output or select Program in Settings.")
            return
        }
        let url = (settings.recordingFolder ?? store.defaultRecordingDirectory)
            .appending(path: "On One \(Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")) \(UUID().uuidString.prefix(6)).mov")
        let currentTexture = exchange.program.current()?.texture
        let size = target?.size ?? currentTexture.map { CGSize(width: $0.width, height: $0.height) }
            ?? CGSize(width: 1920, height: 1080)
        let pcm = currentAudio == SimulatorInput.source.id || currentAudio == SimulatorInput.none.id
            ? nil : audioCapture as? any CapturedAudioSource
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try recorder.start(recordingTo: url, options: settings.recording, sourceSize: size, capturedAudio: pcm != nil)
            pcm?.setPCMHandler { @Sendable [recorder] buffer, time in recorder.appendAudio(buffer, at: time) }
            recordingOutput = wanted
            recording = true
            notice = pcm == nil ? "Recording video" : "Recording video and captured audio"
            publishShow()
        } catch { report(error.localizedDescription) }
    }

    private func saveProgramStill() {
        guard let frame = exchange.program.current() else {
            notice = "Waiting for the first Program frame"
            return
        }
        let directory = settings.recordingFolder ?? store.defaultRecordingDirectory
        let url = directory.appending(path: "On One Still \(UUID().uuidString.prefix(8)).png")
        writeStill(frame, to: url, userInitiated: true)
    }

    private func writeStill(_ frame: OutputFrame, to url: URL, userInitiated: Bool = false) {
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    let space = CGColorSpace(name: CGColorSpace.sRGB)!
                    guard let image = CIImage(mtlTexture: frame.texture, options: [.colorSpace: space]) else {
                        throw RecordingError.noFrames
                    }
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let context = CIContext(mtlDevice: frame.texture.device)
                    try context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: space)
                }.value
                if userInitiated { notice = "Saved \(url.lastPathComponent)" }
            } catch { report(error.localizedDescription) }
        }
    }
}

protocol CapturedAudioSource: AudioCapture {
    func setPCMHandler(_ handler: (@Sendable (CMSampleBuffer, SignalTime) -> Void)?)
}
