# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W5 Assets & Media

- A single-file asset ID is the SHA-256 of its bytes. Asset groups hash the ordered member names, lengths and bytes, using a separate domain per group type. A sequence is a flat folder of images in natural filename order. Its default is 30 fps and the importer accepts an explicit frame rate.
- Managed copies are the default. References retain a local path for use in an unrestricted macOS app session. The watch folder is opt-in and imports files after two matching scans, so there is no dependency on a particular OneDrive path.
- Palette sampling uses sRGB and alpha-aware Lab clustering, ordered from darkest to lightest. A fully transparent image has no palette. Routing inspects sampled pixel opacity and directs transparent images to Emblem.
- Video playback uses an AVFoundation sample reader and a Core Video Metal texture cache for native codecs. A sample reader gives the playback clock explicit control over forward and reverse timestamps. HAP uses the vendored Vidvox decoder on compressed samples and BC textures where available. A bounded decode window and a separately pre-rolled loop start keep file I/O off the render thread.
- Beat sync uses a continuous four-beats-per-bar position supplied by the caller, with host-time and BPM fallback. Kick and drop events use the same one-shot retrigger input. Moving past the end in play-once mode holds the last frame.
