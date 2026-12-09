# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W4b — Generative and utility scenes

- Use the frozen `VisualScene` contract. W3 can register the types in `W4bScenes.types`, precompile the library with `W4bScenes.makeLibrary(device:)`, and lower `W4bQualityAdjustable.quality` independently of the render scale. Shader source lives with the scenes so the Phase 0 package manifest needs no resource changes.
- Resolve scene slots by name into `FrameContext.assets`: `logo` is the Growth alpha mask, `spectrum` is a one-row texture of normalized magnitudes in ascending frequency, and `waveform` is a one-row RG texture of signed, normalized left/right samples. Forward the selected Meters mode as `params["mode"] = .choice(mode)`. Missing spectrum data falls back to the measured band levels. Missing waveform data leaves the graticule visible.
- Meters uses measured signals independently of React. Solid stays spatially uniform and shifts its palette position on kicks. Strobe uses the selected beat subdivision, with a local three-pulse-per-second ceiling before the program flash limiter. Black is an immediate opaque black cue with no scene sliders or audio modulation. Its fade is controlled by the output transition.
