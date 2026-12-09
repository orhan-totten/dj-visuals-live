# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W4a asset scenes

- Keep the Phase 0 `FrameContext` ABI. The compositor supplies the mode as a choice in `AssetSceneInput.mode` and aliases or binds textures through the scene's named slots. Scenes read the context on the render thread. The global chain owner applies Canvas's FX-chain mix using the dry scene output and the post-FX frame. Canvas applies its own effect mix and swipe before that chain.
- Canvas fit interpolates between cover and contain. Swipe at zero puts the effect across the frame, and at one shows the plain source across the frame. The plain source retains its kick response. Temporal Canvas modes use bounded, downsampled source history in the same command queue as the scene. Source selection, output size or history mode changes reset that history.
- Deck Split defaults to the derived mix position. The deck-level option normalizes playing channel faders and uses the mix position when neither playing channel contributes.
