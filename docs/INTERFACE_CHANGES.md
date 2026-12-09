# OOCore interface changes

## Phase 0 · Initial API

Established the initial `OOCore` API for parameters, looks and presets, time and signal publication, frame context, scene descriptors and `VisualScene`, and operator actions. See [Architecture](ARCHITECTURE.md).

Record subsequent public API changes here with the affected workstreams and the source-compatibility plan.

## W1 · Audio signals

- `AudioFeatures` adds raw RMS/peak dBFS and the current AGC gain. Existing scalar fields and default initialization remain available.
- `AudioSpectrum` and the opt-in `SignalBus.latestSpectrum(previous:)` publish 32 logarithmic meter bins and 512 linear waterfall bins. Ordinary snapshots continue to read only scalar signals.
- `SignalBus.latestEvent(_:previous:)` reads the latest event of one kind for consumers that track concurrent onsets and structural events. The existing latest-overall event and publish return value retain their semantics. `latestTempo(previous:)` and `latestDecks(previous:)` expose the existing channels individually.
