import AppKit
import OOAssets
import OOControl
import OOCore
import OOOutput
import OORender
import OOSerato
import SwiftUI
import UniformTypeIdentifiers

/// The control window (SPEC §12): library on the left, Preview/Program with macros, pads and
/// show events in the middle, the inspector on the right and the status bar along the bottom.
struct ControlWindow: View {
    @Bindable var session: ShowSession
    @State private var keyboard = KeyboardMap()
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !session.performance {
                    LibraryColumn(session: session)
                        .frame(width: 250)
                    Divider()
                }
                CenterColumn(session: session)
                if session.inspectorVisible && !session.performance {
                    Divider()
                    Inspector(session: session)
                        .frame(width: 310)
                }
            }
            Divider()
            StatusBar(session: session)
        }
        .frame(minWidth: 1280, minHeight: 800)
        .preferredColorScheme(.dark)
        .background(WindowReader { session.start(controlWindow: $0) })
        .overlay(alignment: .top) { NoticeBanner(session: session) }
        .task {
            // The session polls signals, health and inputs; 30 Hz is plenty for the UI.
            while !Task.isCancelled {
                session.refresh()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        .onAppear(perform: installKeyMonitor)
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        .alert("The flash limiter is off", isPresented: $session.limiterReminder) {
            Button("Turn it back on (Strict)") {
                session.settings.flashPolicy = .strict
                session.publishShow()
            }
            Button("Keep it off", role: .cancel) {}
        } message: {
            Text("Output is not protected against fast flashes. Turn it back on before a public show.")
        }
        .sheet(isPresented: Binding(get: { session.onboarding && !session.restorePrompt },
                                    set: { if !$0 { session.finishOnboarding() } })) {
            OnboardingGuide(session: session)
        }
        .alert("Restore the last show?", isPresented: $session.restorePrompt) {
            Button("Restore") { session.recover(true) }
            Button("Start fresh", role: .cancel) { session.recover(false) }
        } message: {
            Text("On One Visuals did not shut down cleanly last time.")
        }
    }

    /// Routes keys through OOControl's keymap unless a text field is being edited.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            if event.window?.firstResponder is NSTextView { return event }
            guard event.window?.identifier?.rawValue.hasPrefix("control") == true || event.window?.isKeyWindow == true,
                  let key = Self.key(for: event) else { return event }
            var modifiers: KeyModifiers = []
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) { modifiers.insert(.shift) }
            if flags.contains(.command) { modifiers.insert(.command) }
            if flags.contains(.option) { modifiers.insert(.option) }
            if flags.contains(.control) { modifiers.insert(.control) }
            // Leave other Command shortcuts (quit, close, copy) to AppKit.
            if modifiers.contains(.command), modifiers != .command { return event }
            guard let routed = keyboard.route(key, modifiers: modifiers, pressed: event.type == .keyDown,
                                              isRepeat: event.isARepeat, at: .now),
                  case .action(let action, let phase) = routed else { return event }
            session.perform(action, phase: phase)
            return nil
        }
    }

    private static func key(for event: NSEvent) -> KeyboardMap.Key? {
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 48: return .tab
        case 36, 76: return .enter
        case 49: return .space
        case 53: return .escape
        default:
            guard let character = event.charactersIgnoringModifiers?.first else { return nil }
            return .character(character)
        }
    }
}

// MARK: - Library column

private struct LibraryColumn: View {
    @Bindable var session: ShowSession
    @AppStorage("libraryTab") private var tab = 0
    @State private var importing = false
    @State private var savingPreset = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Assets").tag(0)
                Text("Scenes").tag(1)
                Text("Presets").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            switch tab {
            case 0: assets
            case 1: scenes
            default: presets
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: ShowSession.importTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { session.importFiles(urls) }
        }
    }

    private var assets: some View {
        VStack(spacing: 6) {
            Button { importing = true } label: { Label("Import media…", systemImage: "plus") }
                .frame(maxWidth: .infinity)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                    ForEach(session.media) { asset in
                        AssetTile(session: session, asset: asset)
                    }
                }
                .padding(.horizontal, 8)
                if session.media.isEmpty {
                    Text("Drop photos, logos, GIFs, videos or fonts here.\nThey become canvases, emblems, palettes and text.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            session.importFiles(urls)
            return true
        }
    }

    private var scenes: some View {
        List(ShowCatalog.scenes, id: \.id) { scene in
            Button {
                session.selectScene(scene)
            } label: {
                HStack {
                    Text(scene.name)
                    Spacer()
                    Text(scene.category).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(scene.id == session.working.preview.scene.sceneID ? Color.accentColor.opacity(0.3) : nil)
        }
    }

    private var presets: some View {
        VStack(spacing: 6) {
            Button { savingPreset = true } label: { Label("Save current look…", systemImage: "square.and.arrow.down") }
                .frame(maxWidth: .infinity)
                .popover(isPresented: $savingPreset, arrowEdge: .trailing) {
                    PresetSaver(session: session) { savingPreset = false }.padding().frame(width: 280)
                }
            // A plain stack, not a List: a List is a native table on macOS, and its own click and
            // selection handling made dragging a row onto a pad start only some of the time.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    sectionHeader("My presets")
                    if session.userPresets.isEmpty {
                        Text("Save a look and it appears here. Drag it onto a pad to play it.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    ForEach(session.userPresets) { PresetRow(session: session, preset: $0) }
                    sectionHeader("Factory").padding(.top, 10)
                    ForEach(ShowCatalog.factory) { PresetRow(session: session, preset: $0) }
                }
                .padding(.horizontal, 6)
            }
        }
    }
}

private extension LibraryColumn {
    func sectionHeader(_ title: String) -> some View {
        Text(title).font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 4)
    }
}

private struct PresetRow: View {
    let session: ShowSession
    let preset: Preset
    @State private var renaming = false
    @State private var confirmDelete = false
    @State private var newName = ""

    var body: some View {
        let mine = session.isUserPreset(preset)
        // A plain row rather than a Button: a button swallows the mouse-down, so a drag never starts.
        HStack {
            if mine {
                Image(systemName: preset.isFavourite ? "star.fill" : "star").foregroundStyle(.yellow)
                    .onTapGesture { session.favourite(preset) }
            }
            Text(preset.name)
            Spacer()
            EnergyDots(rating: preset.energyRating)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(preset.id == session.working.selectedPreset ? Color.accentColor.opacity(0.3) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onTapGesture { session.load(preset) }
        .onDrag { NSItemProvider(object: preset.id.uuidString as NSString) }
        .contextMenu {
            Button("Load into Preview") { session.load(preset) }
            Menu("Put on pad") {
                ForEach(1...PresetBank.padsPerBank, id: \.self) { pad in
                    Button("Pad \(pad)\(session.preset(for: pad).map { " · replaces \($0.name)" } ?? "")") {
                        session.assign(preset, to: pad)
                    }
                }
            }
            if mine {
                Button(preset.isFavourite ? "Remove from favourites" : "Add to favourites") { session.favourite(preset) }
                Button("Update with current look") { session.overwritePreset(preset) }
                Menu("Energy") {
                    ForEach(EnergyDots.levels, id: \.0) { level, label in
                        Button("\(level) · \(label)") { session.setEnergy(preset, to: level) }
                    }
                    Divider()
                    Button("Not rated") { session.setEnergy(preset, to: nil) }
                }
                Button("Rename…") { newName = preset.name; renaming = true }
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = true }
            }
        }
        .alert("Rename preset", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { session.renamePreset(preset, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \"\(preset.name)\"?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { session.deletePreset(preset) }
        } message: {
            Text("Pads using it are cleared. This cannot be undone.")
        }
    }
}

/// Five small bars showing a preset's energy rating; nothing when unrated.
private struct EnergyDots: View {
    static let levels = [(1, "Calm"), (2, "Warm-up"), (3, "Groove"), (4, "Driving"), (5, "Peak time")]
    let rating: Int?

    var body: some View {
        if let rating {
            HStack(spacing: 1.5) {
                ForEach(1...5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(level <= rating ? Color.orange : Color.gray.opacity(0.3))
                        .frame(width: 3, height: CGFloat(4 + level * 2))
                }
            }
            .frame(height: 14, alignment: .bottom)
            .help("Energy \(rating) · \(Self.levels[rating - 1].1)")
        }
    }
}

private struct AssetTile: View {
    let session: ShowSession
    let asset: StoredAsset
    @State private var confirmDelete = false
    @State private var choosing = false

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Rectangle().fill(.black.opacity(0.4))
                if let url = session.thumbnail(for: asset), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().scaledToFit()
                }
                if asset.record.kind == .model {
                    Image(systemName: "cube.fill").foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(4)
                }
                if asset.isMoving {
                    Image(systemName: "play.circle.fill").foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(4)
                }
                if session.isUsed(asset) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(4)
                }
            }
            .frame(height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(session.isUsed(asset) ? Color.accentColor : .clear, lineWidth: 2))
            Text(asset.record.name).font(.caption2).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { choosing = true }
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.record.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 8).padding(.bottom, 2)
                ForEach(choices, id: \.title) { choice in
                    Button {
                        choosing = false
                        choice.action()
                    } label: {
                        Label(choice.title, systemImage: choice.icon).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                }
            }
            .padding(.vertical, 8)
            .frame(minWidth: 190)
        }
        .contextMenu {
            ForEach(choices, id: \.title) { choice in Button(choice.title, action: choice.action) }
            Divider()
            Button("Delete from library…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("Delete \"\(asset.record.name)\" from the library?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { session.deleteAsset(asset) }
        } message: {
            Text("It is removed from the current look and the app's copy is deleted. Your original file is not touched.")
        }
        .help("\(asset.record.name) · click to choose how to use it, right-click to delete")
    }

    private var choices: [(title: String, icon: String, action: () -> Void)] {
        if asset.record.kind == .font {
            return [("Add text in this font", "textformat", { session.addText(font: session.fontFace(of: asset)) }),
                    ("Use on this look's text", "character.cursor.ibeam", { session.useFont(asset) })]
        }
        if asset.record.kind == .model {
            return [("Use as 3D object", "cube", { session.useModel(asset) }),
                    ("Add as spinning 3D emblem", "rotate.3d", { session.useAsset(asset, asEmblem: true) })]
        }
        var choices = [("Use as canvas", "photo", { session.useAsset(asset, asEmblem: false) }),
                       ("Add as emblem", "seal", { session.useAsset(asset, asEmblem: true) })]
        if let draft = session.paletteDraft(from: asset) {
            choices.append(("Make a palette from its colours", "paintpalette", { session.editingPalette = draft }))
        }
        return choices
    }
}

// MARK: - Centre column

private struct CenterColumn: View {
    @Bindable var session: ShowSession
    @State private var savingPreset = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Monitor(title: "PREVIEW", frames: session.exchange.preview, session: session)
                VStack {
                    Button { session.perform(.takePreview) } label: {
                        Label("Take", systemImage: "arrow.right.circle.fill").labelStyle(.iconOnly).font(.title)
                    }
                    .buttonStyle(.plain)
                    .help("Take Preview to Program (Enter)")
                    Toggle("Live", isOn: $session.settings.liveEdit).toggleStyle(.button).controlSize(.small)
                        .help("Edits go straight to Program")
                    Button { savingPreset = true } label: { Label("Save", systemImage: "square.and.arrow.down") }
                        .controlSize(.small)
                        .keyboardShortcut("s", modifiers: .command)
                        .help("Save the Preview look as a preset (⌘S)")
                        .popover(isPresented: $savingPreset, arrowEdge: .bottom) {
                            PresetSaver(session: session) { savingPreset = false }.padding().frame(width: 280)
                        }
                }
                Monitor(title: "PROGRAM", frames: session.exchange.program, session: session, live: true)
            }
            .frame(maxHeight: .infinity)
            MacroStrip(session: session)
            HStack(alignment: .top, spacing: 12) {
                PadGrid(session: session)
                ShowEventsPanel(session: session)
                    .frame(width: session.performance ? 320 : 230)
            }
        }
        .padding(10)
    }
}

private struct Monitor: View {
    let title: String
    let frames: OutputFrames
    let session: ShowSession
    var live = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.bold()).foregroundStyle(live ? .red : .secondary)
                if live, session.cues.blackout { Text("BLACKOUT").font(.caption.bold()).foregroundStyle(.orange) }
                if live, session.health.limiterActive { Text("LIMITER").font(.caption.bold()).foregroundStyle(.yellow) }
            }
            FrameMonitor(device: session.device, frames: frames, blitter: session.blitter)
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(.black)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(live ? Color.red.opacity(0.7) : .gray.opacity(0.4)))
        }
    }
}

private struct FrameMonitor: NSViewRepresentable {
    let device: any MTLDevice
    let frames: OutputFrames
    let blitter: OutputBlitter

    func makeNSView(context: Context) -> FrameDisplayView {
        FrameDisplayView(device: device, frames: frames, blitter: blitter, aspect: .fit)
    }

    func updateNSView(_ nsView: FrameDisplayView, context: Context) {}
}

private struct MacroStrip: View {
    let session: ShowSession

    var body: some View {
        HStack(spacing: 14) {
            ForEach(ShowCatalog.macros, id: \.id) { param in
                ParamSlider(session: session, param: param, compact: true)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct PadGrid: View {
    @Bindable var session: ShowSession
    /// The pad a preset is being dragged over, outlined so the drop target is clear.
    @State private var targetedPad: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PADS").font(.caption.bold()).foregroundStyle(.secondary)
                Picker("Bank", selection: Binding(get: { session.bank }, set: { session.selectBank($0) })) {
                    ForEach(0..<PresetBank.count, id: \.self) { Text("Bank \($0 + 1)").tag($0) }
                }
                .frame(width: 120)
                Spacer()
                Text("Drag a preset onto a pad").font(.caption2).foregroundStyle(.tertiary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(1...PresetBank.padsPerBank, id: \.self) { pad in
                    let preset = session.preset(for: pad)
                    Button { session.perform(.pad(pad)) } label: {
                        VStack(spacing: 2) {
                            Text("\(pad)").font(.caption2).foregroundStyle(.secondary)
                            Text(preset?.name ?? "—").font(.callout).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: session.performance ? 64 : 40)
                        .background(preset != nil && preset?.id == session.working.selectedPreset ? Color.accentColor.opacity(0.35)
                                    : Color.gray.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .overlay {
                        if targetedPad == pad { RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: 2) }
                    }
                    .onDrop(of: [.plainText, .utf8PlainText], isTargeted: Binding(
                        get: { targetedPad == pad },
                        set: { targetedPad = $0 ? pad : (targetedPad == pad ? nil : targetedPad) }
                    )) { providers in
                        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) })
                        else { return false }
                        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                            guard let text = object as? NSString, let id = UUID(uuidString: text as String) else { return }
                            Task { @MainActor in
                                guard let preset = session.presets.first(where: { $0.id == id }) else { return }
                                session.assign(preset, to: pad)
                            }
                        }
                        return true
                    }
                    .contextMenu {
                        Button("Clear pad") { session.assign(nil, to: pad) }
                        Button("Learn MIDI") { session.beginMIDILearn(for: .pad(pad)) }
                    }
                }
            }
        }
    }
}

private struct ShowEventsPanel: View {
    let session: ShowSession

    private let events: [(Action, String, String)] = [
        (.blackout(.fade), "Blackout", "K"), (.strobe, "Strobe", "Space"), (.flashWhite, "Flash", "F"),
        (.drop, "Drop", ""), (.kickBoost, "Kick boost", ""), (.invert, "Invert", ""),
        (.freezeFrame, "Freeze", ""), (.logoFlash, "Logo", ""), (.panic, "Panic", "Esc Esc"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SHOW EVENTS").font(.caption.bold()).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(events.indices, id: \.self) { index in
                    let (action, name, key) = events[index]
                    EventButton(session: session, action: action, name: name, key: key)
                }
            }
            HStack {
                Button("Tap (T)") { session.perform(.tapTempo) }
                Button("Downbeat") { session.perform(.downbeatReset) }
            }
            .controlSize(.small)
        }
    }
}

private struct EventButton: View {
    let session: ShowSession
    let action: Action
    let name: String
    let key: String
    @State private var held = false

    var body: some View {
        let momentary = ShowCatalog.momentary(action)
        VStack(spacing: 0) {
            Text(name).font(.callout)
            if !key.isEmpty { Text(key).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(session.isActive(action) || held ? Color.orange.opacity(0.5) : Color.gray.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !held else { return }
                held = true
                session.perform(action, phase: momentary ? .pressed : .triggered)
            }
            .onEnded { _ in
                held = false
                if momentary { session.perform(action, phase: .released) }
            })
        .contextMenu { Button("Learn MIDI") { session.beginMIDILearn(for: action) } }
    }
}

// MARK: - Inspector

private struct Inspector: View {
    @Bindable var session: ShowSession
    @AppStorage("inspectorTab") private var tab = "Tune"

    var body: some View {
        VStack(spacing: 0) {
            TabStrip(tabs: ["Tune", "FX", "Look", "Auto", "Input", "Output"], selection: $tab)
                .padding(8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case "Tune": tune
                    case "FX":
                        ResetHeader(session: session, title: "Effects", params: ShowCatalog.fx)
                        ForEach(ShowCatalog.fx, id: \.id) { ParamSlider(session: session, param: $0) }
                    case "Look": look
                    case "Auto": AutoPanel(session: session)
                    case "Input": InputPanel(session: session)
                    default: OutputPanel(session: session)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
        }
    }

    @ViewBuilder private var tune: some View {
        let scene = session.selectedScene
        ResetHeader(session: session, title: scene.name, params: scene.params)
        if !scene.modes.isEmpty {
            Picker("Mode", selection: Binding(get: { session.working.preview.scene.mode },
                                              set: { mode in session.editLook { $0.scene.mode = mode } })) {
                ForEach(scene.modes, id: \.self) { Text($0.capitalized).tag($0) }
            }
        }
        if scene.params.isEmpty {
            Text("This scene has no extra controls.").foregroundStyle(.secondary)
        }
        ForEach(scene.params, id: \.id) { ParamSlider(session: session, param: $0) }
    }

    @ViewBuilder private var look: some View {
        MediaInLook(session: session)
        Divider()
        TextInLook(session: session)
        Divider()
        PaletteSection(session: session)
        Divider()
        HStack {
            Button("Shuffle (X)") { session.perform(.shuffle) }
            Button("Roll scene (N)") { session.perform(.rollScene) }
        }
    }
}

private struct PresetSaver: View {
    let session: ShowSession
    var onDone: () -> Void = {}
    @State private var name = ""
    @AppStorage("lastPresetEnergy") private var energy = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save look as preset").font(.headline)
            Text("Saves what Preview shows: scene, settings, palette, effects, canvas and emblems.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name, prompt: Text(session.selectedScene.name))
                .onSubmit(saveNew)
            Picker("Energy", selection: $energy) {
                ForEach(EnergyDots.levels, id: \.0) { level, label in Text("\(level) · \(label)").tag(level) }
            }
            .help("Auto-pilot uses this to pick calm looks in breakdowns and big ones on drops")
            HStack {
                Button("Save new", action: saveNew).keyboardShortcut(.defaultAction)
                if let current = session.selectedPreset, session.isUserPreset(current) {
                    Button("Update \"\(current.name)\"") {
                        session.overwritePreset(current)
                        onDone()
                    }
                }
            }
        }
    }

    private func saveNew() {
        session.savePreset(name: name.isEmpty ? session.selectedScene.name : name, updating: false, energy: energy)
        name = ""
        onDone()
    }
}

private struct MediaInLook: View {
    let session: ShowSession

    private static let positions: [(String, Float, Float)] = [
        ("Centre", 0.5, 0.5), ("Top left", 0.15, 0.17), ("Top right", 0.85, 0.17),
        ("Bottom left", 0.15, 0.83), ("Bottom right", 0.85, 0.83),
    ]

    var body: some View {
        let look = session.working.preview
        Text("Media in this look").font(.headline)
        if let canvas = look.scene.assets["source"] {
            HStack {
                thumb(canvas)
                VStack(alignment: .leading) {
                    Text("Canvas").font(.caption).foregroundStyle(.secondary)
                    Text(session.asset(id: canvas)?.record.name ?? "Missing media").lineLimit(1)
                }
                Spacer()
                Button { session.clearCanvas() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove the canvas")
            }
        }
        if let model = look.scene.assets[ShowSession.modelSlot] {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    thumb(model)
                    VStack(alignment: .leading) {
                        Text("3D object").font(.caption).foregroundStyle(.secondary)
                        Text(session.asset(id: model)?.record.name ?? "Missing model").lineLimit(1)
                    }
                    Spacer()
                    Button { session.clearModel() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove the 3D object")
                }
                if look.scene.sceneID == ObjectScene.descriptor.id {
                    Picker("Style", selection: Binding(
                        get: { look.scene.mode ?? ObjectScene.descriptor.modes[0] },
                        set: { mode in session.editLook { $0.scene.mode = mode } })) {
                        ForEach(ObjectScene.descriptor.modes, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    Text("It spins and pulses with the kick. Shape it with Scale, Turn Speed and Tilt in Scene, and link any of them to the music under React to.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Button("Show it") { if let asset = session.asset(id: model) { session.useModel(asset) } }
                        .help("Switch this look to the Object scene")
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.12)))
        }
        ForEach(Array(look.overlays.enumerated()), id: \.offset) { index, overlay in
            if overlay.kind == .emblem { emblem(overlay, at: index) }
        }
        if look.scene.assets["source"] == nil && look.scene.assets[ShowSession.modelSlot] == nil
            && !look.overlays.contains(where: { $0.kind == .emblem }) {
            Text("None. Click a tile in Assets to choose how to use it: as the canvas, an emblem, the 3D object or a spinning 3D emblem.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func emblem(_ overlay: Look.Overlay, at index: Int) -> some View {
        let x = overlay.params["x"]?.scalar ?? 0.5
        let y = overlay.params["y"]?.scalar ?? 0.5
        let isModel = session.asset(id: overlay.assetID)?.record.kind == .model
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                thumb(overlay.assetID)
                VStack(alignment: .leading) {
                    Text(isModel ? "3D emblem" : "Emblem").font(.caption).foregroundStyle(.secondary)
                    Text(session.asset(id: overlay.assetID)?.record.name ?? "Missing media").lineLimit(1)
                }
                Spacer()
                Button { session.removeOverlay(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this emblem")
            }
            Picker("Position", selection: Binding(
                get: { Self.positions.firstIndex { abs($0.1 - x) < 0.01 && abs($0.2 - y) < 0.01 } ?? 0 },
                set: { choice in
                    session.setOverlay(index, "x", to: Self.positions[choice].1)
                    session.setOverlay(index, "y", to: Self.positions[choice].2)
                })) {
                ForEach(Self.positions.indices, id: \.self) { Text(Self.positions[$0].0).tag($0) }
            }
            emblemSlider("Size", "size", 1.0 / 3.0, 0.05...1, overlay: overlay, index: index)
            emblemSlider("Opacity", "opacity", 1, 0...1, overlay: overlay, index: index)
            if isModel {
                emblemSlider("Spin", ModelEmblems.spin, ModelEmblems.defaultSpin, 0...4, overlay: overlay, index: index)
                emblemSlider("Tilt", ModelEmblems.tilt, 0.42, 0...1, overlay: overlay, index: index)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.12)))
    }

    private func emblemSlider(_ title: String, _ key: ParamID, _ fallback: Float, _ range: ClosedRange<Float>,
                              overlay: Look.Overlay, index: Int) -> some View {
        ResettableSlider(title, value: Binding(get: { overlay.params[key]?.scalar ?? fallback },
                                               set: { session.setOverlay(index, key, to: $0) }),
                         in: range, default: fallback, compact: true)
    }

    @ViewBuilder private func thumb(_ id: AssetID?) -> some View {
        Group {
            if let asset = session.asset(id: id), let url = session.thumbnail(for: asset), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(.gray.opacity(0.3))
            }
        }
        .frame(width: 40, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

private struct TextInLook: View {
    let session: ShowSession

    var body: some View {
        let look = session.working.preview
        HStack {
            Text("Text").font(.headline)
            Spacer()
            Button { session.addText() } label: { Label("Add text", systemImage: "plus") }
                .disabled(session.textLayerCount >= TextKeys.maximumLayers)
                .help("Add a line of text such as the DJ's name, the event or socials")
        }
        ForEach(Array(look.overlays.enumerated()), id: \.offset) { index, overlay in
            if overlay.kind == .text { TextLayerEditor(session: session, overlay: overlay, index: index) }
        }
        if session.textLayerCount == 0 {
            Text("Put the DJ's name, the event, a hashtag or socials on screen. Each layer can hold several lines; ] and [ (or a pad) step through them live.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TextLayerEditor: View {
    let session: ShowSession
    let overlay: Look.Overlay
    let index: Int
    @State private var draft = ""
    @State private var choosingFont = false

    private static let heights: [(String, Float)] = [
        ("Top", 0.12), ("Upper", 0.3), ("Centre", 0.5), ("Lower", 0.7), ("Bottom", 0.88),
    ]

    var body: some View {
        let font = TextKeys.choice(overlay, TextKeys.font) ?? TextStyle.defaultFont
        let family = TextFonts.family(of: font)
        let lines = TextKeys.lines(overlay.text)
        let current = lines.isEmpty ? 0 : Int(overlay.params[TextKeys.line]?.scalar ?? 0) % lines.count
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Text layer").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { session.removeOverlay(at: index) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this text")
            }
            TextEditor(text: $draft)
                .font(.body)
                .frame(height: 58)
                .scrollContentBackground(.hidden)
                .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.25)))
                .help("One line per row. Fields fill in live: " + TextKeys.fields.map { "\($0.token) \($0.meaning)" }
                    .joined(separator: ", "))
                .onAppear { draft = overlay.text ?? "" }
                .onChange(of: overlay.text) { _, text in if (text ?? "") != draft { draft = text ?? "" } }
                .task(id: draft) {
                    // Commit after a short pause so typing does not fill the undo history.
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled, draft != (overlay.text ?? "") { session.setOverlayText(index, to: draft) }
                }
            Text("Fields: " + TextKeys.fields.map(\.token).joined(separator: " "))
                .font(.caption2).foregroundStyle(.secondary)
            if lines.count > 1 {
                Picker("Showing", selection: Binding(get: { current }, set: { session.showLine($0, of: index) })) {
                    ForEach(lines.indices, id: \.self) { Text(lines[$0]).lineLimit(1).tag($0) }
                }
                .help("The line on screen now. ] and [ step through them during the show")
            }
            LabeledContent("Font") {
                Button { choosingFont = true } label: {
                    Text(family).font(.custom(font, size: 15)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .popover(isPresented: $choosingFont, arrowEdge: .leading) {
                    FontBrowser(selected: font, sample: lines.first ?? "On One", library: session.libraryFonts) {
                        session.setOverlay(index, TextKeys.font, choice: $0)
                    }
                }
                .help("Every font on this Mac, plus fonts you import into the library")
            }
            let faces = TextFonts.faces(in: family)
            if faces.count > 1 {
                Picker("Style", selection: Binding(get: { font }, set: { session.setOverlay(index, TextKeys.font, choice: $0) })) {
                    ForEach(faces, id: \.postScriptName) { Text($0.styleName).tag($0.postScriptName) }
                }
            }
            let solid = TextKeys.is3D(overlay)
            Picker("Depth", selection: Binding(get: { solid ? "3d" : "flat" },
                                               set: { session.setOverlay(index, TextKeys.dimension, choice: $0) })) {
                Text("Flat").tag("flat")
                Text("3D").tag("3d")
            }
            .pickerStyle(.segmented)
            .help("3D extrudes the letters from the font itself and lights them with the palette")
            if solid {
                choice("3D look", TextKeys.look3D, ObjectScene.descriptor.modes.map { ($0, $0.capitalized) },
                       ObjectScene.descriptor.modes[0])
                    .help("Shatter, Dust and Voxel break the letters apart with the kick")
                if TextKeys.choice(overlay, TextKeys.look3D) == "dust" {
                    slider("Dust density", TextKeys.dustDensity, TextKeys.defaultDustDensity, 0.02...1)
                        .help("More points make the letters solid and easy to read; fewer make a light haze")
                    slider("Dust spread", TextKeys.dustSpread, TextKeys.defaultDustSpread, 0...1)
                        .help("How far the points drift from the letters. Low keeps the words sharp")
                }
                choice("Turn", TextKeys.turn, TextKeys.Turn.allCases.map { ($0.rawValue, $0.label) },
                       TextKeys.Turn.sway.rawValue)
                slider("Thickness", TextKeys.thickness, TextKeys.defaultThickness, 0.05...1)
            } else {
                choice("Motion", TextKeys.motion, TextMotion.allCases.map { ($0.rawValue, $0.label) }, TextMotion.steady.rawValue)
                choice("Colour", TextKeys.colour, TextColouring.allCases.map { ($0.rawValue, $0.label) },
                       TextColouring.white.rawValue)
            }
            choice("Entrance", TextKeys.entrance, TextEntrance.allCases.map { ($0.rawValue, $0.label) },
                   TextEntrance.fade.rawValue)
            choice("Layer", TextKeys.placement, TextKeys.Placement.allCases.map { ($0.rawValue, $0.label) },
                   TextKeys.Placement.clean.rawValue)
                .help(TextKeys.Placement.allCases.map { "\($0.label): \($0.help)" }.joined(separator: ". "))
            Picker("Stack", selection: Binding(get: { TextKeys.isBehind(overlay) ? "behind" : "front" },
                                               set: { session.setOverlay(index, TextKeys.stack, choice: $0) })) {
                Text("In front of 3D models and logos").tag("front")
                Text("Behind 3D models and logos").tag("behind")
            }
            .help("Behind puts the text under logo and model emblems, and in the Object scene behind its model")
            if !solid {
                HStack {
                    Toggle("Outline", isOn: Binding(get: { TextKeys.toggle(overlay, TextKeys.outline) },
                                                    set: { session.setOverlay(index, TextKeys.outline, toggle: $0) }))
                    Toggle("Shadow", isOn: Binding(get: { TextKeys.toggle(overlay, TextKeys.shadow) },
                                                   set: { session.setOverlay(index, TextKeys.shadow, toggle: $0) }))
                }
            }
            let y = overlay.params[TextKeys.y]?.scalar ?? 0.5
            Picker("Position", selection: Binding(
                get: { Self.heights.firstIndex { abs($0.1 - y) < 0.01 } ?? -1 },
                set: { choice in
                    guard Self.heights.indices.contains(choice) else { return }
                    session.setOverlay(index, TextKeys.x, to: 0.5)
                    session.setOverlay(index, TextKeys.y, to: Self.heights[choice].1)
                })) {
                ForEach(Self.heights.indices, id: \.self) { Text(Self.heights[$0].0).tag($0) }
                if !Self.heights.contains(where: { abs($0.1 - y) < 0.01 }) { Text("Custom").tag(-1) }
            }
            slider("Size", TextKeys.size, TextKeys.defaultSize, 0.04...0.6)
            slider("Spacing", TextKeys.spacing, 1, 0.6...2.5)
            slider("Opacity", TextKeys.opacity, 1, 0...1)
            slider("React", TextKeys.react, TextKeys.defaultReact, 0...1)
                .help("How much the text swells and jumps with the music")
            choice("React to", TextKeys.reactTo, TextKeys.Source.allCases.map { ($0.rawValue, $0.label) },
                   TextKeys.Source.kick.rawValue)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.12)))
    }

    private func choice(_ title: String, _ key: ParamID, _ options: [(String, String)], _ fallback: String) -> some View {
        Picker(title, selection: Binding(get: { TextKeys.choice(overlay, key) ?? fallback },
                                         set: { session.setOverlay(index, key, choice: $0) })) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }

    private func slider(_ title: String, _ key: ParamID, _ fallback: Float, _ range: ClosedRange<Float>) -> some View {
        ResettableSlider(title, value: Binding(get: { overlay.params[key]?.scalar ?? fallback },
                                               set: { session.setOverlay(index, key, to: $0) }),
                         in: range, default: fallback, compact: true)
    }
}

/// Searchable list of every font family, each drawn in its own face with the layer's own words.
private struct FontBrowser: View {
    let selected: String
    let sample: String
    let library: [String]
    let onPick: (String) -> Void
    @State private var search = ""
    @State private var families: [String] = []

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let shown = query.isEmpty ? families : families.filter { $0.localizedCaseInsensitiveContains(query) }
        let yours = query.isEmpty ? library : library.filter { $0.localizedCaseInsensitiveContains(query) }
        let selectedFamily = TextFonts.family(of: selected)
        VStack(spacing: 6) {
            TextField("Search \(families.count) fonts", text: $search)
                .textFieldStyle(.roundedBorder)
            List {
                if !yours.isEmpty {
                    Section("Your fonts") {
                        ForEach(yours, id: \.self) { name in
                            row(title: TextFonts.family(of: name) + " " + TextFonts.styleName(of: name), font: name,
                                isSelected: name == selected) { onPick(name) }
                        }
                    }
                }
                Section("On this Mac") {
                    ForEach(shown, id: \.self) { family in
                        row(title: family, font: family, isSelected: family == selectedFamily) {
                            onPick(TextFonts.defaultFace(in: family) ?? family)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .padding(8)
        .frame(width: 330, height: 440)
        .onAppear { if families.isEmpty { families = TextFonts.families() } }
    }

    private func row(title: String, font: String, isSelected: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 1) {
                Text(sample).font(.custom(font, size: 18)).lineLimit(1)
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.25) : Color.clear)
    }
}

private struct InputPanel: View {
    @Bindable var session: ShowSession

    var body: some View {
        Text("DJ controller").font(.headline)
        Picker("Profile", selection: Binding(get: { session.settings.controllerProfile },
                                             set: { session.setControllerProfile($0) })) {
            Text("Auto-detect").tag("auto")
            Text("Learned faders").tag("learned")
            Divider()
            ForEach(session.controllerProfiles, id: \.id) { Text($0.name).tag($0.id) }
        }
        if let profile = session.activeProfile {
            Label("\(profile.name)\(profile.verification == .unverified ? " · mapping not yet verified on hardware" : "")",
                  systemImage: "dial.medium").font(.caption)
        } else if session.settings.controllerProfile == "auto" {
            Text(session.midiDevices.isEmpty ? "No MIDI devices connected." : "No profile for: \(session.midiDevices.joined(separator: ", "))")
                .font(.caption).foregroundStyle(.secondary)
        }
        DeckMeters(decks: session.scope.decks?.value ?? DeckState(), live: session.liveDeck)
        Divider()
        Text("Audio").font(.headline)
        Picker("Source", selection: Binding(get: { session.settings.audioSource }, set: { id in
            session.settings.audioSource = id
            session.configureAudio()
        })) {
            ForEach(session.availableAudio, id: \.id) { Text($0.name).tag($0.id) }
        }
        VStack(alignment: .leading, spacing: 2) {
            ResettableSlider("Sensitivity", value: Binding(get: { min(2, max(0, session.settings.gain)) }, set: { value in
                session.settings.gain = value
                session.configureAudio()
            }), in: 0...2, default: 1, label: "\(Int((min(2, session.settings.gain) * 100).rounded()))%")
            HStack {
                Text("No reaction")
                Spacer()
                Text("Very reactive")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .help("How hard the visuals react to the sound. Levels adapt to the input, so turn this down if quiet speakers still make everything max out.")
        Toggle("Auto gain", isOn: Binding(get: { session.settings.autoGain }, set: {
            session.settings.autoGain = $0
            session.configureAudio()
        }))
        HStack {
            Button("Open audio capture permissions…") { session.openAudioPrivacySettings() }
            Button("Setup guide…") { session.onboarding = true }
        }
        .controlSize(.small)
        Divider()
        Text("Tempo").font(.headline)
        Picker("Phrase", selection: Binding(get: { session.settings.phraseBars }, set: {
            session.settings.phraseBars = $0
            session.configureAudio()
        })) {
            ForEach([8, 16, 32], id: \.self) { Text("\($0) bars").tag($0) }
        }
        ResettableSlider("AV offset", value: Binding(get: { session.settings.avOffset }, set: {
            session.settings.avOffset = $0.rounded()
            session.configureAudio()
        }), in: -100...200, default: 0, label: "\(Int(session.settings.avOffset)) ms")
        Divider()
        Text("Levels").font(.headline)
        BandMeters(audio: session.scope.audio?.value ?? AudioFeatures())
    }
}

private struct BandMeters: View {
    let audio: AudioFeatures

    var body: some View {
        let bands: [(String, Float)] = [("Sub", audio.sub), ("Kick", audio.kick), ("Bass", audio.bass),
                                        ("Mid", audio.lowMid), ("Snare", audio.snareBody), ("Vox", audio.vocal),
                                        ("Pres", audio.presence), ("Air", audio.hatsAir)]
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(bands, id: \.0) { name, value in
                VStack(spacing: 2) {
                    GeometryReader { proxy in
                        VStack { Spacer(minLength: 0)
                            Rectangle().fill(.green.gradient)
                                .frame(height: proxy.size.height * CGFloat(min(1, max(0, value))))
                        }
                    }
                    .frame(height: 60)
                    Text(name).font(.system(size: 8))
                }
            }
        }
    }
}

private struct OutputPanel: View {
    @Bindable var session: ShowSession
    @State private var confirmingOff = false

    var body: some View {
        Text("Outputs").font(.headline)
        ForEach(session.outputConfigs, id: \.id) { config in
            HStack {
                Toggle(config.name, isOn: Binding(get: { session.activeOutputs.contains(config.id) },
                                                   set: { session.setOutput($0, id: config.id) }))
                Spacer()
                Toggle("Full screen", isOn: Binding(get: { config.fullscreen }, set: { on in
                    var updated = config
                    updated.fullscreen = on
                    session.updateOutput(updated)
                }))
                .toggleStyle(.checkbox).controlSize(.small)
                .disabled(!session.activeOutputs.contains(config.id))
                Button("Identify") { session.identifyOutput(config.id) }.controlSize(.small)
            }
        }
        Text("Turn on a screen to send the show there. A windowed output can be dragged onto another screen, which it then fills. Double-click it or press F to switch full screen; Esc leaves it.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("Toggle output (O)") { session.toggleOutput() }
        Picker("Frame rate", selection: Binding(get: { session.settings.frameRate },
                                                set: { session.setFrameRate($0) })) {
            ForEach(ShowSettings.frameRates, id: \.self) { rate in
                Text(rate == 0 ? "Match display" : "\(rate) fps").tag(rate)
            }
        }
        Text("30 fps saves battery and looks smooth for most shows. Match display runs at up to 120 fps on ProMotion screens.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        Text("Safety").font(.headline)
        Picker("Flash limiter", selection: Binding(get: { session.settings.flashPolicy }, set: { policy in
            if policy == .off { confirmingOff = true } else {
                session.settings.flashPolicy = policy
                session.publishShow()
            }
        })) {
            Text("Strict").tag(FlashPolicy.strict)
            Text("Standard").tag(FlashPolicy.standard)
            Text("Off").tag(FlashPolicy.off)
        }
        .confirmationDialog("Turn the flash limiter off?", isPresented: $confirmingOff) {
            Button("Turn off — I accept responsibility", role: .destructive) {
                session.settings.flashPolicy = .off
                session.publishShow()
            }
        } message: {
            Text("Fast full-screen flashes can trigger seizures in people with photosensitive epilepsy. "
                 + "Standard allows up to 3 flashes a second; Strict is safer for public venues.")
        }
        ResettableSlider("Take morph", value: $session.settings.morphSeconds, in: 0...8, default: ShowSettings().morphSeconds,
                         label: String(format: "%.1f s", session.settings.morphSeconds))
        Divider()
        RemotePanel(session: session)
        Divider()
        HStack {
            Button(session.recording ? "Stop recording" : "Record (R)") { session.toggleRecording() }
            Button("Still (S)") { session.perform(.saveStill) }
        }
        if !session.problems.isEmpty {
            Divider()
            Text("Problems").font(.headline)
            ForEach(session.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
        }
    }
}

// MARK: - Palettes

private struct PaletteSection: View {
    @Bindable var session: ShowSession

    var body: some View {
        HStack {
            Text("Palette").font(.headline)
            Spacer()
            Button("New palette…") {
                session.editingPalette = SavedPalette(name: "", colors: session.working.preview.palette)
            }
            .controlSize(.small)
            .help("Type your brand's hex codes, pick colours, or start from this look's colours")
        }
        if !session.savedPalettes.isEmpty {
            Text("Yours").font(.caption).foregroundStyle(.secondary)
            ForEach(session.savedPalettes) { palette in
                strip(palette.name, palette.colors)
                    .contextMenu {
                        Button("Edit…") { session.editingPalette = palette }
                        Button("Delete", role: .destructive) { session.deletePalette(palette) }
                    }
                    .help("Click to use · right-click to edit or delete")
            }
            Toggle("Shuffle and Auto use only my palettes", isOn: Binding(
                get: { session.settings.ownPalettesOnly }, set: { session.setOwnPalettesOnly($0) }))
                .help("Keeps a branded night on brand when looks change by themselves")
            Text("Built in").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(ShowCatalog.palettes) { palette in strip(palette.name, palette.colors) }
            .sheet(item: $session.editingPalette) { draft in
                PaletteEditor(session: session, draft: draft)
            }
    }

    private func strip(_ name: String, _ colors: [PaletteColor]) -> some View {
        let current = session.working.preview.palette == colors
        return Button { session.editLook { $0.palette = colors } } label: {
            PaletteStrip(colors: colors)
                .frame(height: 18)
                .overlay(alignment: .leading) { Text(name).font(.caption2).padding(.leading, 4).shadow(radius: 2) }
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(current ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}

private struct PaletteStrip: View {
    let colors: [PaletteColor]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(colors.indices, id: \.self) { Rectangle().fill(colors[$0].swiftUI) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

private extension PaletteColor {
    var swiftUI: Color { Color(.sRGB, red: Double(red), green: Double(green), blue: Double(blue)) }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(red: Float(ns.redComponent), green: Float(ns.greenComponent), blue: Float(ns.blueComponent))
    }
}

/// Make or change a palette: up to eight colours, as hex codes or picked, turned into the five a scene uses.
private struct PaletteEditor: View {
    let session: ShowSession
    let draft: SavedPalette
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var colors: [PaletteColor] = []
    @State private var hexes: [String] = []
    @State private var pasted = ""
    @State private var sortDarkToLight = true

    private var result: [PaletteColor] { PaletteMaker.scenePalette(from: colors, keepOrder: !sortDarkToLight) }
    private var isNew: Bool { !session.savedPalettes.contains { $0.id == draft.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isNew ? "New palette" : "Edit palette").font(.headline)
            TextField("Name", text: $name, prompt: Text("Brand name"))
            HStack {
                TextField("Paste hex codes", text: $pasted, prompt: Text("#E30613  #1D1D1B  #FFFFFF"))
                    .onSubmit(addPasted)
                Button("Add", action: addPasted).disabled(PaletteMaker.colors(inText: pasted).isEmpty)
            }
            .help("Paste from your brand guidelines: every hex code in the text is added")
            ForEach(colors.indices, id: \.self) { index in
                HStack {
                    ColorPicker("", selection: Binding(get: { colors[index].swiftUI }, set: { color in
                        colors[index] = PaletteColor(color)
                        hexes[index] = PaletteMaker.hex(colors[index])
                    }), supportsOpacity: false)
                    .labelsHidden()
                    TextField("Hex", text: Binding(get: { hexes[index] }, set: { text in
                        hexes[index] = text
                        if let color = PaletteMaker.color(hex: text) { colors[index] = color }
                    }))
                    .font(.body.monospaced())
                    .frame(width: 100)
                    Button { remove(index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).disabled(colors.count <= 1)
                }
            }
            Button("Add colour") { append(PaletteColor(red: 1, green: 1, blue: 1)) }
                .disabled(colors.count >= 8)
            Toggle("Sort dark to light", isOn: $sortDarkToLight)
                .help("Scenes use the first colour as the background and the last for highlights. Turn off to set the order yourself")
            VStack(alignment: .leading, spacing: 3) {
                Text("What the scenes get").font(.caption).foregroundStyle(.secondary)
                PaletteStrip(colors: result).frame(height: 26)
                Text("Background → highlights. Fewer than five colours are blended to fill the gaps.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) {
                        session.deletePalette(draft)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and use") {
                    session.savePalette(SavedPalette(id: draft.id, name: name, colors: result))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(colors.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            name = draft.name
            colors = draft.colors.isEmpty ? [PaletteColor(red: 0.05, green: 0.05, blue: 0.06)] : draft.colors
            hexes = colors.map(PaletteMaker.hex)
        }
    }

    private func addPasted() {
        for color in PaletteMaker.colors(inText: pasted) where colors.count < 8 { append(color) }
        pasted = ""
    }

    private func append(_ color: PaletteColor) {
        colors.append(color)
        hexes.append(PaletteMaker.hex(color))
    }

    private func remove(_ index: Int) {
        colors.remove(at: index)
        hexes.remove(at: index)
    }
}

// MARK: - Phone/iPad preset remote

private struct RemotePanel: View {
    @Bindable var session: ShowSession

    var body: some View {
        Text("Remote").font(.headline)
        Toggle("Let a phone or iPad pick presets", isOn: Binding(get: { session.settings.remoteEnabled },
                                                                 set: { session.setRemote(enabled: $0) }))
        Text("Anyone on the same Wi-Fi with the code can load your saved presets, and nothing else: no settings, effects, blackout or outputs. Nothing leaves your local network.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if session.settings.remoteEnabled {
            Picker("A tap on the remote", selection: Binding(get: { session.settings.remoteGoesLive },
                                                             set: { session.setRemoteGoesLive($0) })) {
                Text("Goes to the screen").tag(true)
                Text("Goes to Preview").tag(false)
            }
            switch session.remoteState {
            case .ready:
                let addresses = session.remoteAddresses
                if let first = addresses.first {
                    HStack(alignment: .top, spacing: 12) {
                        if let qr = QRCode.image(for: first) {
                            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132)
                                .background(.white).clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Scan with the phone's camera, or open:").font(.caption)
                            ForEach(addresses, id: \.self) { address in
                                Text(address.replacingOccurrences(of: "/?k=\(session.settings.remoteCode)", with: ""))
                                    .font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Text("Code \(session.settings.remoteCode)").font(.title3.monospaced().bold())
                            Button("New code") { session.newRemoteCode() }.controlSize(.small)
                                .help("Signs out every phone using the old code")
                        }
                    }
                } else {
                    Text("This Mac isn't on Wi-Fi or Ethernet, so phones can't reach it.")
                        .font(.caption).foregroundStyle(.orange)
                }
            case .starting:
                Text("Starting…").font(.caption).foregroundStyle(.secondary)
            case .failed(let reason):
                Text("The remote couldn't start: \(reason)").font(.caption).foregroundStyle(.orange)
            case .stopped:
                EmptyView()
            }
        }
    }
}

// MARK: - Parameter slider with modulation popover

private struct ParamSlider: View {
    let session: ShowSession
    let param: Param
    var compact = false
    @State private var editingMod = false

    var body: some View {
        let slots = session.working.preview.scene.modSlots[param.id] ?? []
        let ends = ShowCatalog.ends(for: param)
        let changed = abs(session.parameter(param) - param.default) > 0.0005
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(param.name).font(compact ? .caption : .callout).lineLimit(1)
                    .onTapGesture(count: 2) { session.setParameter(param.id, value: param.default) }
                Spacer(minLength: 2)
                if changed {
                    Button { session.setParameter(param.id, value: param.default) } label: {
                        Image(systemName: "arrow.counterclockwise").font(compact ? .caption2 : .caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Reset \(param.name) to default")
                }
                Button { editingMod = true } label: {
                    Text("≈").font(.callout.bold()).foregroundStyle(slots.isEmpty ? Color.secondary : Color.cyan)
                }
                .buttonStyle(.plain)
                .help("Make this react to the music")
                .popover(isPresented: $editingMod) { ModEditor(session: session, param: param).frame(width: 340) }
            }
            Slider(value: Binding(get: { session.parameter(param) }, // resettable-ok: ParamSlider resets and snaps
                                  set: { session.setParameter(param.id, value: Self.snapped($0, for: param)) }),
                   in: param.min...max(param.min + 0.0001, param.max))
                .controlSize(compact ? .small : .regular)
            if !compact {
                ZStack {
                    if ends.centred { Text("off").foregroundStyle(.tertiary) }
                    HStack {
                        Text(ends.low)
                        Spacer()
                        Text(ends.high)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .help("\(param.name): \(ends.low) ↔ \(ends.high). Double-click the name to reset.")
        .contextMenu {
            Button("Reset to default") { session.setParameter(param.id, value: param.default) }
            if !slots.isEmpty { Button("Stop reacting to the music") { session.setSlots([], for: param.id) } }
            Button("Learn MIDI") { session.beginMIDILearn(for: param.id) }
            if let binding = session.binding(for: .parameter(param.id)) {
                Toggle("12 o'clock is the default", isOn: Binding(
                    get: { binding.centred }, set: { session.setCentred($0, for: .parameter(param.id)) }))
            }
        }
    }
}

/// Section title with a button that puts every setting in it back to default.
private struct ResetHeader: View {
    let session: ShowSession
    let title: String
    let params: [Param]

    var body: some View {
        HStack {
            Text(title).font(.headline).lineLimit(1)
            Spacer()
            if !params.isEmpty {
                Button("Reset all") { session.resetParameters(params) }
                    .controlSize(.small)
                    .disabled(session.isDefault(params))
                    .help("Put every setting here back to default and stop them reacting to the music")
            }
        }
    }
}

extension ParamSlider {
    /// Within 4% of the range, the value sticks to the default (zero for effects) or to either end,
    /// so "off" is easy to hit with a mouse or trackpad.
    static func snapped(_ value: Float, for param: Param) -> Float {
        guard param.max > param.min else { return value }
        return ResettableSlider.snapped(value, in: param.min...param.max, to: [param.default])
    }
}

private struct ModEditor: View {
    let session: ShowSession
    let param: Param

    private var slots: [ModSlot] { session.working.preview.scene.modSlots[param.id] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(param.name) reacts to…").font(.headline)
            ForEach(Array(slots.enumerated()), id: \.offset) { index, current in
                // SwiftUI can read a row's binding once more after the row is removed, so never index blindly.
                SlotRow(slot: Binding(get: { slots.indices.contains(index) ? slots[index] : current },
                                      set: { update(index, $0) }),
                        remove: { remove(index) })
                Divider()
            }
            if slots.count < 4 {
                Menu("Add source") {
                    ForEach(ModSourceOption.all) { source in
                        Button(source.label) {
                            let hit = source.id.hasPrefix("event.")
                            session.setSlots(slots + [ModSlot(sourceID: source.id, mode: hit ? .hit : .follow,
                                                              attackMS: hit ? 5 : 20, releaseMS: hit ? 250 : 120,
                                                              amount: 0.5)], for: param.id)
                        }
                    }
                }
            }
        }
        .padding(12)
    }

    private func update(_ index: Int, _ slot: ModSlot) {
        var copy = slots
        guard copy.indices.contains(index) else { return }
        copy[index] = slot
        session.setSlots(copy, for: param.id)
    }

    private func remove(_ index: Int) {
        var copy = slots
        guard copy.indices.contains(index) else { return }
        copy.remove(at: index)
        session.setSlots(copy, for: param.id)
    }
}

private struct SlotRow: View {
    @Binding var slot: ModSlot
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(ModSourceOption.label(for: slot.sourceID)).bold()
                Spacer()
                Picker("", selection: $slot.mode) {
                    Text("Follow").tag(ModSlot.Mode.follow)
                    Text("Hit").tag(ModSlot.Mode.hit)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                Button(role: .destructive, action: remove) { Image(systemName: "xmark.circle") }.buttonStyle(.plain)
            }
            ResettableSlider("Amount", value: $slot.amount, in: -1...1, default: 1, label: "\(Int(slot.amount * 100))%",
                             stops: [0], compact: true)
            ResettableSlider("Attack", value: $slot.attackMS, in: 0...1000, default: 0, label: "\(Int(slot.attackMS)) ms",
                             compact: true)
            ResettableSlider("Release", value: $slot.releaseMS, in: 0...4000, default: 0,
                             label: "\(Int(slot.releaseMS)) ms", compact: true)
            HStack {
                Picker("Curve", selection: $slot.curve) {
                    Text("Linear").tag(ParamCurve.linear)
                    Text("Exp").tag(ParamCurve.exponential)
                    Text("Log").tag(ParamCurve.logarithmic)
                    Text("S").tag(ParamCurve.sCurve)
                }
                Toggle("Quantize", isOn: $slot.quantizeToBeat)
            }
            .controlSize(.small)
        }
        .font(.caption)
    }
}

// MARK: - Status bar

private struct StatusBar: View {
    let session: ShowSession

    var body: some View {
        let tempo = session.scope.tempo?.value ?? TempoState()
        let audio = session.scope.audio?.value
        HStack(spacing: 14) {
            Label(session.detectedSerato ? "Serato" : "No Serato", systemImage: session.detectedSerato ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(session.detectedSerato ? .green : .secondary)
            HStack(spacing: 4) {
                Text(tempoLabel(tempo)).monospacedDigit()
                ForEach(1...4, id: \.self) { beat in
                    Circle().fill(tempo.source != .unavailable && beat == tempo.beatInBar ? Color.orange : Color.gray.opacity(0.4))
                        .frame(width: 7, height: 7)
                }
                if tempo.source != .unavailable {
                    Text("bar \(tempo.barInPhrase)/\(tempo.phraseLengthBars)").monospacedDigit()
                }
            }
            deck("A", session.trackA)
            deck("B", session.trackB)
            if session.trackC != nil { deck("C", session.trackC) }
            if session.trackD != nil { deck("D", session.trackD) }
            if let live = session.liveDeck { Text("LIVE \(live.letter)").foregroundStyle(.green) }
            if session.settings.autoPilot.mode != .off {
                Label(session.autoPilotQueued ? "AUTO · next downbeat" : "AUTO", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.cyan)
            }
            Spacer()
            Text(audio.map { String(format: "in %.0f dB", $0.rmsDBFS) } ?? "no input").monospacedDigit()
            Text("\(session.health.framesPerSecond) fps").monospacedDigit()
            Text("GPU \(session.health.gpuPercent)%").monospacedDigit()
            if session.health.dropped > 0 { Text("dropped \(session.health.dropped)").foregroundStyle(.orange) }
            if session.health.limiterActive { Text("LIMITER").foregroundStyle(.yellow) }
            if session.recording { Label("REC", systemImage: "record.circle").foregroundStyle(.red) }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func tempoLabel(_ tempo: TempoState) -> String {
        switch tempo.source {
        case .unavailable: return "No tempo · tap T"
        case .link: return String(format: "Link %d · %.1f BPM", tempo.peerCount, tempo.bpm)
        default: return String(format: "%@ · %.1f BPM", "\(tempo.source)".capitalized, tempo.bpm)
        }
    }

    @ViewBuilder private func deck(_ name: String, _ track: SeratoTrack?) -> some View {
        if let track {
            Text("Deck \(name) ▶ \(track.artist) – \(track.title)").frame(maxWidth: 220, alignment: .leading)
        }
    }
}

private struct NoticeBanner: View {
    @Bindable var session: ShowSession

    var body: some View {
        if let notice = session.notice {
            Text(notice)
                .font(.callout)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(2.5))
                    if session.notice == notice { session.notice = nil }
                }
        }
    }
}

/// Hands the hosting NSWindow to the session once it exists.
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.identifier = NSUserInterfaceItemIdentifier("control")
                onWindow(window)
                #if DEBUG
                // Debug aid for headless checks: `-ONONE_SNAPSHOT /path.png` saves the control window's layout.
                if let path = UserDefaults.standard.string(forKey: "ONONE_SNAPSHOT") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                        guard let content = window.contentView,
                              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
                        content.cacheDisplay(in: content.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                }
                #endif
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Auto-pilot and track rules

private struct AutoPanel: View {
    let session: ShowSession
    @State private var timerSeconds = 60.0
    @State private var editingRules = false

    private enum ModeChoice: Hashable { case off, bars(Int), timer, trackChange, drop }
    private enum PoolChoice: Hashable { case shuffle, favourites, bank(Int), factory, user, tagged(String) }

    var body: some View {
        let settings = session.settings.autoPilot
        Text("Auto-pilot").font(.headline)
        Text("Changes Program on its own, landing on the downbeat. Preview is left alone.")
            .font(.caption).foregroundStyle(.secondary)
        Picker("Change", selection: Binding(get: { modeChoice(settings.mode) }, set: { setMode($0) })) {
            Text("Off").tag(ModeChoice.off)
            ForEach(AutoPilotMode.Bars.allCases, id: \.self) { Text("Every \($0.rawValue) bars").tag(ModeChoice.bars($0.rawValue)) }
            Text("On a timer").tag(ModeChoice.timer)
            Text("On track change").tag(ModeChoice.trackChange)
            Text("On drop").tag(ModeChoice.drop)
        }
        if case .timer(let seconds) = settings.mode {
            // Log scale, so seconds and half-hours both get room; resets to a minute.
            ResettableSlider("Every", value: Binding(get: { log(seconds) }, set: { value in
                let next = exp(value).rounded()
                timerSeconds = next
                session.setAutoPilot { $0.mode = .timer(next) }
            }), in: log(5)...log(1_800), default: log(60), label: Self.duration(seconds))
        }
        Picker("From", selection: Binding(get: { poolChoice(settings.pool) }, set: { setPool($0) })) {
            Text("Shuffle scenes").tag(PoolChoice.shuffle)
            Text("Favourite presets").tag(PoolChoice.favourites)
            Text("Factory presets").tag(PoolChoice.factory)
            Text("My presets").tag(PoolChoice.user)
            ForEach(0..<PresetBank.count, id: \.self) { Text("Bank \($0 + 1)").tag(PoolChoice.bank($0 + 1)) }
            ForEach(tags, id: \.self) { Text("Tagged \"\($0)\"").tag(PoolChoice.tagged($0)) }
        }
        Toggle("Match the energy of the music", isOn: Binding(get: { settings.energyAware },
                                                              set: { value in session.setAutoPilot { $0.energyAware = value } }))
            .help("Breakdowns pick calm looks, drops pick high-energy looks")
        Toggle("Keep my media and logo", isOn: Binding(get: { session.lockAssets }, set: { session.lockAssets = $0 }))
            .help("Auto changes keep the current model, canvas, logos and text. Presets you pick yourself always bring their own")
        Divider()
        Text("Track rules").font(.headline)
        Text("\(session.trackRules.rules.count) rule\(session.trackRules.rules.count == 1 ? "" : "s"). "
             + "A rule fires when its track goes live.").font(.caption).foregroundStyle(.secondary)
        if let track = session.liveTrack {
            Text("Live: \(track.artist) – \(track.title)").font(.caption).lineLimit(2)
        }
        HStack {
            Button("Edit rules…") { editingRules = true }
            Button("Tag live track") { session.tagLiveTrackWithCurrentLook() }
                .disabled(session.liveTrack == nil || session.working.selectedPreset == nil)
                .help("When this track goes live again, load the current preset")
        }
        .sheet(isPresented: $editingRules) { RulesEditor(session: session) }
    }

    private var tags: [String] {
        Array(Set(session.presets.flatMap(\.tags))).sorted()
    }

    private func modeChoice(_ mode: AutoPilotMode) -> ModeChoice {
        switch mode {
        case .off: .off
        case .bars(let bars): .bars(bars.rawValue)
        case .timer: .timer
        case .trackChange: .trackChange
        case .drop: .drop
        }
    }

    private func setMode(_ choice: ModeChoice) {
        let mode: AutoPilotMode = switch choice {
        case .off: .off
        case .bars(let bars): .bars(AutoPilotMode.Bars(rawValue: bars) ?? .eight)
        case .timer: .timer(timerSeconds)
        case .trackChange: .trackChange
        case .drop: .drop
        }
        session.setAutoPilot { $0.mode = mode }
    }

    private func poolChoice(_ pool: PresetPool) -> PoolChoice {
        switch pool {
        case .shuffleScenes: .shuffle
        case .favourites: .favourites
        case .bank(let bank): .bank(bank)
        case .folder(let folder): folder == "Factory" ? .factory : .user
        case .tagged(let tag): .tagged(tag)
        }
    }

    private func setPool(_ choice: PoolChoice) {
        let pool: PresetPool = switch choice {
        case .shuffle: .shuffleScenes
        case .favourites: .favourites
        case .bank(let bank): .bank(bank)
        case .factory: .folder("Factory")
        case .user: .folder("User")
        case .tagged(let tag): .tagged(tag)
        }
        session.setAutoPilot { $0.pool = pool }
    }

    private static func duration(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) s" : String(format: "%.1f min", seconds / 60)
    }
}

private struct DeckMeters: View {
    let decks: DeckState
    let live: DeckID?

    var body: some View {
        // Channels 3 and 4 appear once they are used, so a two-deck setup looks as before.
        let left = DeckID.allCases.filter { decks.lookSide(of: $0) == .left && shown($0) }
        let right = DeckID.allCases.filter { decks.lookSide(of: $0) == .right && shown($0) }
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(left, id: \.self) { channel($0.letter, decks[deck: $0], live == $0, thru: decks[deck: $0].side == .thru) }
            VStack(spacing: 2) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.gray.opacity(0.3)).frame(height: 4)
                        Circle().fill(.white).frame(width: 10, height: 10)
                            .offset(x: (proxy.size.width - 10) * CGFloat(min(1, max(0, decks.crossfader))))
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 14)
                Text("X-fade").font(.system(size: 8))
            }
            ForEach(right, id: \.self) { channel($0.letter, decks[deck: $0], live == $0, thru: decks[deck: $0].side == .thru) }
        }
        .frame(height: 64)
    }

    private func shown(_ deck: DeckID) -> Bool {
        deck == .a || deck == .b || decks[deck: deck].fader > 0.01 || decks[deck: deck].side != deck.defaultSide
    }

    private func channel(_ name: String, _ deck: DeckState.Channel, _ isLive: Bool, thru: Bool = false) -> some View {
        VStack(spacing: 2) {
            GeometryReader { proxy in
                VStack { Spacer(minLength: 0)
                    Rectangle().fill(isLive ? Color.green : Color.gray)
                        .frame(height: proxy.size.height * CGFloat(min(1, max(0, deck.fader))))
                }
            }
            .frame(width: 14)
            // The jog wheel turning (arrow shows the direction), so a controller's jog mapping can be checked.
            let jog = deck.jogSpeed(at: SignalTime.now.seconds)
            Image(systemName: jog >= 0 ? "arrow.clockwise" : "arrow.counterclockwise")
                .font(.system(size: 8))
                .foregroundStyle(.cyan)
                .opacity(abs(jog) > 0.03 ? 1 : 0)
            Text(thru ? name + "·T" : name).font(.caption2.bold()).foregroundStyle(isLive ? .green : .secondary)
                .help(thru ? "Channel \(name) bypasses the crossfader (THRU)" : "Channel \(name)")
        }
    }
}

/// Equal-width tabs that always fit their column (a segmented Picker grows to its own ideal width).
private struct TabStrip: View {
    let tabs: [String]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                Button { selection = tab } label: {
                    Text(tab)
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == tab ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 5).fill(selection == tab ? Color.accentColor : .clear))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary))
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Track rules editor

private struct RulesEditor: View {
    let session: ShowSession
    @Environment(\.dismiss) private var dismiss
    @State private var rules: [TrackRule] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Track rules").font(.title2.bold())
            Text("When a track goes live and every condition of a rule matches, its actions run. Rules run top to bottom.")
                .font(.callout).foregroundStyle(.secondary)
            if let track = session.liveTrack {
                Text("Live now: \(track.artist) – \(track.title)\(track.genre.map { " · \($0)" } ?? "")")
                    .font(.caption).foregroundStyle(.green)
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach($rules) { $rule in
                        RuleCard(session: session, rule: $rule) { rules.removeAll { $0.id == rule.id } }
                    }
                    if rules.isEmpty {
                        Text("No rules yet. Add one, or use “Tag live track” while a track is playing.")
                            .foregroundStyle(.secondary).padding()
                    }
                }
            }
            HStack {
                Button { rules.append(TrackRule(conditions: [.contains(.genre, "")], results: [.setPool(.favourites)])) } label: {
                    Label("Add rule", systemImage: "plus")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    session.saveRules(TrackRules(rules))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
        .onAppear { rules = session.trackRules.rules }
    }
}

private struct RuleCard: View {
    let session: ShowSession
    @Binding var rule: TrackRule
    let delete: () -> Void

    static let fields: [(TrackRule.Field, String)] = [
        (.title, "Title"), (.artist, "Artist"), (.genre, "Genre"), (.album, "Album"),
        (.comment, "Comment"), (.grouping, "Grouping"), (.key, "Key"), (.crate, "Crate"), (.playlist, "Playlist"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("On", isOn: $rule.enabled).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                Text("When").font(.headline)
                if let track = session.liveTrack, !TrackRules([rule]).evaluate(track).isEmpty {
                    Text("matches the live track").font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Button(role: .destructive, action: delete) { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            ForEach(rule.conditions.indices, id: \.self) { index in
                HStack {
                    condition(index)
                    Button { rule.conditions.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).disabled(rule.conditions.count == 1)
                }
            }
            Menu("and…") {
                Button("Text matches") { rule.conditions.append(.contains(.artist, "")) }
                Button("BPM between") { rule.conditions.append(.bpmRange(min: 120, max: 130)) }
            }
            .fixedSize()
            Text("Then").font(.headline)
            ForEach(rule.results.indices, id: \.self) { index in
                HStack {
                    result(index)
                    Button { rule.results.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).disabled(rule.results.count == 1)
                }
            }
            Menu("and also…") {
                if let first = session.presets.first { Button("Load a preset") { rule.results.append(.loadPreset(first.id)) } }
                Button("Load a random tagged preset") { rule.results.append(.loadTaggedPreset("")) }
                Button("Change the auto-pilot looks") { rule.results.append(.setPool(.favourites)) }
                if let media = session.media.first { Button("Use media as canvas") { rule.results.append(.setCanvasSource(media.id)) } }
            }
            .fixedSize()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
        .opacity(rule.enabled ? 1 : 0.55)
    }

    @ViewBuilder private func condition(_ index: Int) -> some View {
        switch rule.conditions[index] {
        case .equals(let field, let text), .contains(let field, let text):
            let exact = if case .equals = rule.conditions[index] { true } else { false }
            Picker("", selection: Binding(get: { field }, set: { set(index, field: $0, exact: exact, text: text) })) {
                ForEach(Self.fields, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().frame(width: 110)
            Picker("", selection: Binding(get: { exact }, set: { set(index, field: field, exact: $0, text: text) })) {
                Text("contains").tag(false)
                Text("is").tag(true)
            }
            .labelsHidden().frame(width: 100)
            TextField("text", text: Binding(get: { text }, set: { set(index, field: field, exact: exact, text: $0) }))
        case .bpmRange(let low, let high):
            Text("BPM from")
            TextField("", value: Binding(get: { low }, set: { rule.conditions[index] = .bpmRange(min: $0, max: high) }),
                      format: .number).frame(width: 60)
            Text("to")
            TextField("", value: Binding(get: { high }, set: { rule.conditions[index] = .bpmRange(min: low, max: $0) }),
                      format: .number).frame(width: 60)
            Spacer()
        }
    }

    private func set(_ index: Int, field: TrackRule.Field, exact: Bool, text: String) {
        rule.conditions[index] = exact ? .equals(field, text) : .contains(field, text)
    }

    private enum Kind: Hashable { case preset, tagged, pool, canvas }

    @ViewBuilder private func result(_ index: Int) -> some View {
        let current = rule.results[index]
        Picker("", selection: Binding(get: { kind(current) }, set: { change(index, to: $0) })) {
            Text("Load preset").tag(Kind.preset)
            Text("Load random preset tagged").tag(Kind.tagged)
            Text("Auto-pilot looks from").tag(Kind.pool)
            Text("Use as canvas").tag(Kind.canvas)
        }
        .labelsHidden().frame(width: 210)
        switch current {
        case .loadPreset(let id):
            Picker("", selection: Binding(get: { id }, set: { rule.results[index] = .loadPreset($0) })) {
                ForEach(session.presets) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
        case .loadTaggedPreset(let tag):
            TextField("tag", text: Binding(get: { tag }, set: { rule.results[index] = .loadTaggedPreset($0) }))
        case .setPool(let pool):
            Picker("", selection: Binding(get: { pool }, set: { rule.results[index] = .setPool($0) })) {
                Text("Favourite presets").tag(PresetPool.favourites)
                Text("Shuffle scenes").tag(PresetPool.shuffleScenes)
                Text("Factory presets").tag(PresetPool.folder("Factory"))
                Text("My presets").tag(PresetPool.folder("User"))
                ForEach(1...PresetBank.count, id: \.self) { Text("Bank \($0)").tag(PresetPool.bank($0)) }
            }
            .labelsHidden()
        case .setCanvasSource(let asset):
            Picker("", selection: Binding(get: { asset }, set: { rule.results[index] = .setCanvasSource($0) })) {
                ForEach(session.media) { Text($0.record.name).tag($0.id) }
            }
            .labelsHidden()
        }
    }

    private func kind(_ result: TrackRule.Result) -> Kind {
        switch result {
        case .loadPreset: .preset
        case .loadTaggedPreset: .tagged
        case .setPool: .pool
        case .setCanvasSource: .canvas
        }
    }

    private func change(_ index: Int, to kind: Kind) {
        switch kind {
        case .preset: if let first = session.presets.first { rule.results[index] = .loadPreset(first.id) }
        case .tagged: rule.results[index] = .loadTaggedPreset("")
        case .pool: rule.results[index] = .setPool(.favourites)
        case .canvas: if let first = session.media.first { rule.results[index] = .setCanvasSource(first.id) }
        }
    }
}

// MARK: - First-run guide

private struct OnboardingGuide: View {
    @Bindable var session: ShowSession
    @State private var step = 0
    @State private var acknowledged = false
    @State private var importing = false

    private let titles = ["Before you start", "Sound", "Serato and your controller", "Your media", "Outputs"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(titles[step]).font(.title2.bold())
                Spacer()
                Text("\(step + 1) of \(titles.count)").foregroundStyle(.secondary)
            }
            Divider()
            Group {
                switch step {
                case 0: safety
                case 1: sound
                case 2: serato
                case 3: media
                default: outputs
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                if step > 0 && step < titles.count - 1 { Button("Skip guide") { session.finishOnboarding() } }
                if step < titles.count - 1 {
                    Button("Continue") { step += 1 }
                        .keyboardShortcut(.defaultAction)
                        .disabled(step == 0 && !acknowledged)
                } else {
                    Button("Start") { session.finishOnboarding() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 560, height: 460)
        .interactiveDismissDisabled(step == 0 && !acknowledged)
        .fileImporter(isPresented: $importing, allowedContentTypes: ShowSession.importTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { session.importFiles(urls) }
        }
    }

    @ViewBuilder private var safety: some View {
        Label("Flashing lights", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
        Text("These visuals can flash and strobe. Flashing light can trigger seizures in people with photosensitive epilepsy.")
        Text("The flash limiter is on (Strict) and keeps output within the usual broadcast guidance. Leave it on for public shows.")
            .foregroundStyle(.secondary)
        Text("At venues, put a sign at the door saying the show uses flashing lights, and tell the promoter.")
            .foregroundStyle(.secondary)
        Toggle("I understand, and I'll warn the audience", isOn: $acknowledged)
    }

    @ViewBuilder private var sound: some View {
        Text("Pick what the visuals listen to. With Serato running, choose Serato DJ Pro to hear the mix directly. All Mac audio hears whatever your Mac is playing, from any app. Otherwise use an audio interface or the microphone.")
        Picker("Listen to", selection: Binding(get: { session.settings.audioSource }, set: { id in
            session.settings.audioSource = id
            session.configureAudio()
        })) {
            ForEach(session.availableAudio, id: \.id) { Text($0.name).tag($0.id) }
        }
        HStack {
            Button("Allow microphone access") { session.requestMicrophoneAccess() }
            Button("Allow Serato audio capture…") { session.openAudioPrivacySettings() }
        }
        Text("Ask macOS now so no permission prompt appears mid-set. If quiet speakers make everything max out, lower Sensitivity in the Input tab.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private var serato: some View {
        Text("Tempo comes from Ableton Link when Serato shares it, otherwise from the kick drum.")
        VStack(alignment: .leading, spacing: 4) {
            Text("In Serato DJ Pro:").font(.headline)
            Text("1. Setup → DJ Preferences: turn on Sync and Snap to Beatgrid.")
            Text("2. Click Link at the top of the screen.")
            Text("3. Keep Serato's play history on (it is by default): track names come from it.")
        }
        Divider()
        Text("Controller").font(.headline)
        if let profile = session.activeProfile {
            Label("\(profile.name) found. Its faders and crossfader steer the visuals.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            Text("Plug in your DJ controller and it is picked up automatically (DDJ-FLX4, REV1, SB3, 1000SRT, Rane One, Mixtrack Pro FX, Denon MC7000). Others can be learned in the Input tab.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var media: some View {
        Text("Add your own photos, logos, GIFs, videos and 3D models. Photos and videos become backgrounds; logos with transparency become emblems you can place and resize in the Look tab; 3D models (USDZ, OBJ, STL…) become a reactive 3D object or a spinning 3D emblem over any scene; fonts (TTF, OTF) appear in the font list for text in the Look tab.")
        Button { importing = true } label: { Label("Import media…", systemImage: "plus") }
        Text("\(session.media.count) item\(session.media.count == 1 ? "" : "s") in your library.").foregroundStyle(.secondary)
        Text("Save looks you like with ⌘S, then drag them onto the pads to play them live.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @ViewBuilder private var outputs: some View {
        Text("Plug in the projector or screen, then open the Output tab to send Program to it full screen. The output window never shows menus or a cursor.")
        Text("Keys to remember").font(.headline)
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            GridRow { Text("Enter").bold(); Text("Take Preview to Program") }
            GridRow { Text("Space").bold(); Text("Strobe (while held)") }
            GridRow { Text("K").bold(); Text("Blackout") }
            GridRow { Text("Esc Esc").bold(); Text("Panic: fade to black and stop effects") }
            GridRow { Text("T").bold(); Text("Tap tempo") }
            GridRow { Text("⌘S").bold(); Text("Save the look as a preset") }
        }
        Text("You can open this guide again from the Input tab.").font(.callout).foregroundStyle(.secondary)
    }
}
