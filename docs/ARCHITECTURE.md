# On One Visuals architecture

`OnOneVisuals` is the SwiftUI/AppKit application target. The ten local Swift packages are Swift 6 libraries with independent tests and a macOS 14.2 floor. `OOCore` has no package dependencies. The other packages depend on `OOCore` and communicate through shared value types.

| Module | Phase 0 public entry points |
| --- | --- |
| OOAudio | `AudioInput`, `AudioCapture`, `AudioAnalysis` |
| OOTempo | `TempoClock`, `TempoGrid` |
| OOSerato | `SeratoBridge`, `SeratoSessionReader`, `SeratoTrack` |
| OOSim | `SeratoSimulator`, `SimulatorCue` |
| OOControl | `ControlRouter`, `ActionPhase`, `PresetBank` |
| OOMod | `ModEngine`, `Modulation` |
| OORender | `FrameGraph`, `RenderFormat` |
| OOAssets | `AssetLibrary`, `AssetRecord`, `AssetKind`, `ISFParser` |
| OOOutput | `OutputWindows`, `OutputAssignment`, `TextureOutput`, `ProgramRecorder` |

## Frozen OOCore contracts

- **Parameters** use stable string `ParamID` keys. `Param` describes the name, numeric default and bounds, curve and smoothing in seconds. `ParamValue` stores a scalar, toggle or choice. `ModSlot` stores a source ID, mode, attack and release in milliseconds, signed amount (−1 to 1), curve and beat quantization.
- **Looks** store a primary `SceneLook` with scene ID, mode, parameters, modulation slots and asset references. `Look` adds a palette, effects, an optional second layer, and overlays. `Preset` adds stable identity and library metadata, and encodes as JSON with integer `schema: 1`. Asset references are string IDs.
- **Time and signals** use `SignalTime` in monotonic uptime nanoseconds, available through `SignalTime.now`. Each `SignalSample<Value>` contains a value and the producer timestamp. Logging uses the `OOLog.subsystem` OSLog namespace.
- **Publish and read** using `SignalBus.publish(audio:)`, `publish(tempo:)`, `publish(decks:)`, `publish(event:)` and `snapshot(previous:)`. The bus allocates its atomic storage on initialization. Publications and reads make bounded attempts with no lock or heap allocation. A publish can return false when another producer owns the channel or when the timestamp is older than the published value. Use one producer per channel where possible. A reader supplies its own previous snapshot, so it retains the prior channel value if a write overlaps the read. The four channels can have different timestamps. A new bus has no samples.
- **Signal payloads** are `AudioFeatures` (normalized scalar features, short-term LUFS, signed stereo correlation and status flags), `TempoState` (source, BPM, absolute beat, normalized beat/bar phase, one-based bar/phrase, peers), `DeckState` (A/B controller state and mix state), and `SignalEvent` (kind, optional deck, strength). A consumer can deduplicate events by timestamp. The channel is a latest-value mailbox.
- **Scenes** conform to the §8.2 `VisualScene` protocol in `OOCore`. `SceneDescriptor` carries `id`, `name`, `category`, `params` and `modes`; the string IDs are stable. Construct a scene with an `MTLDevice` and `MTLLibrary`. On the render thread call `resize(to:scale:)` on size changes, `update(context:)` before encoding, then `encode(into:target:)` with a caller-owned command buffer and texture. Size is in pixels. The caller owns command buffer submission. `FrameContext` provides the current signals, resolved parameter values, time, beat, palette and resolved Metal textures.
- **Actions** model the show events and keyboard intents in SPEC §11.3 and §12.1. Pad indices are one-based. Holding or releasing a momentary action is routed as an `OOControl.ActionPhase`. Output fullscreen keys belong to the output window.

Subsequent workstreams can extend these contracts compatibly and must record public `OOCore` changes in [Interface changes](INTERFACE_CHANGES.md).

## CI

`scripts/ci.sh` uses the XcodeGen on PATH, builds and tests the arm64 Xcode scheme, and runs each package suite in its own `.build` directory. On a runner that already restricts subprocesses, `ONONE_CI_NESTED_SANDBOX=0` avoids a second sandbox for local SwiftPM manifests. `ONONE_CI_HEADLESS=1` builds the same app and XCTest bundle and runs the bundle directly without Xcode's test-manager service.

## Foundation render path

`PulseSimulator` publishes a simulated kick band on a background timer. The SwiftUI Program monitor and the AppKit output use `CAMetalLayer` drawables. Each surface drives `PulseScene` from a `CAMetalDisplayLink` on a dedicated render thread. Each callback samples the bus, passes a `FrameContext` to the scene, submits a clear pass and presents the drawable. AppKit owns window placement, backing scale and cursor rectangles on the main thread.

On launch the output uses another display at fullscreen size when available. On a single display it opens as a borderless window. The control window's **O** shortcut toggles the output. The output accepts **F** or a double-click for fullscreen and **Esc** to leave fullscreen.
