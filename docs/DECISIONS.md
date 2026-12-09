# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W7 — App UI and Outputs

- Use 1440 × 900 as the default control size and keep all regions available at 1280 × 800. The single-display default is a corner output window. Saved outputs are keyed by stable display UUID and reconnect with their prior assignment and settings.
- Program monitoring and Syphon consume completed Metal textures. The local Syphon transport is vendored from the upstream Metal-capable revision under its licence. Fixed resolutions refer to emitted frame size. Display presentation fits that raster to the display without stretching it a second time.
- Start recorder timing with the first submitted video frame. Use a center crop and retain exact, even-sized aspect dimensions. Captured PCM enters separately with a monotonic timestamp so the audio workstream can supply the same capture stream without file I/O on its callback.
