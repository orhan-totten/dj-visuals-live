# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
