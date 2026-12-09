# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W3 render core

- Each output keeps its own frame graph and temporal history. Program and Preview are independent looks. A Take blends their scene composites before global FX. The output owner can mirror a single Program frame to additional sinks.
- Deck blends interpolate from pure A through the selected blend to pure B. In live-deck mode the configured scene transition follows live-deck updates. Crossfader mode uses the raw fader with an optional curve and inversion.
- Scenes declare their render target pixel format when registered. The default is linear RGBA16Float. Canvas media explicitly opts out of histogram exposure. Overlay textures and extracted palettes arrive through the render API from the owning media and UI workstreams.
- The limiter evaluates the final candidate, including overlays and fades, so either can be held when they exceed the exposure-change rate. Strict limits detected large changes to one every 334 ms. Standard uses a larger area and delta threshold. The output remains on the last presented drawable during a watchdog restart.
- Scene and overlay authoring, media-frame palette extraction and artwork selection are supplied by W4, W5 and W7. The renderer accepts their textures and palette colours through its input contracts.
