# Decisions

## Phase 0

- Work directly on local `main` as directed by the Phase 0 handoff. Phase 1 uses workstream branches.
- SPEC §4.1 defines responsibilities for later workstreams. Phase 0 exposes protocol seams and shared data types. `OOApp` is the `OnOneVisuals` Xcode application target.
- The deployment minimum is macOS 14.2. `OOCore` uses an internal C11 target for lock-free 64-bit atomics, with no external dependencies.
- The signal bus is latest-value per channel. Timestamps are monotonic uptime nanoseconds. Consumers retain their prior snapshot for reads that overlap a write. The event channel carries the latest event, including onset velocity, and consumers that need lossless delivery will use a separate event stream. Track metadata and spectrum buffers have distinct ownership and are outside the scalar snapshot.
- Presets start at schema 1. The decoder rejects unsupported schemas and supplies defaults for missing optional preset metadata.
- The Phase 0 scene is a gently pulsing Metal clear colour. It uses a deterministic 120 BPM kick signal from OOSim and needs no shader compiler. Each preview surface renders the same sampled signal on its own display link. Shared Program frame distribution belongs to the compositor work.
- Open the output on launch. Prefer a display other than the control window's display for borderless fullscreen. With only one display, place the borderless output in a corner so the control window remains available.

## W1 Audio & Tempo

- Capture selects one source at a time. Core Audio input UIDs identify hardware and loopback devices. The Serato selection persists while its app is closed, and a PID selection waits for that PID to register with the audio HAL. The first two input channels feed the stereo analysis path, with mono duplicated.
- PCM overflow drops incoming frames and counts them. Frame timestamps preserve capture time and expose discontinuities to the consumer.
- The fast filterbank publishes every 128 samples at 44.1 and 48 kHz, with comparable hop time at other device rates. A separate 1024/512 stereo power FFT supplies spectral features and meter bins. Raw level meters read before gain, and eight-second rolling percentiles normalize feature levels after gain.
- Structure uses the last available BPM, initially 120, and rearms after sustained low sub energy during playback. It detects a controller bass release from the live deck and its low-EQ state. Two seconds of input silence clear the accumulated build and drop state.
- Spectrum readers opt in to the larger SignalBus channel. Per-kind event mailboxes preserve simultaneous events for consumers, including kick events used by the tempo tracker.
