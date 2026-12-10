# OOCore interface changes

## Phase 0 · Initial API

Established the initial `OOCore` API for parameters, looks and presets, time and signal publication, frame context, scene descriptors and `VisualScene`, and operator actions. See [Architecture](ARCHITECTURE.md).

Record subsequent public API changes here with the affected workstreams and the source-compatibility plan.

## W1 · Audio signals

- `AudioFeatures` adds raw RMS/peak dBFS and the current AGC gain. Existing scalar fields and default initialization remain available.
- `AudioSpectrum` and the opt-in `SignalBus.latestSpectrum(previous:)` publish 32 logarithmic meter bins and 512 linear waterfall bins. Ordinary snapshots continue to read only scalar signals.
- `SignalBus.latestEvent(_:previous:)` reads the latest event of one kind for consumers that track concurrent onsets and structural events. The existing latest-overall event and publish return value retain their semantics. `latestTempo(previous:)` and `latestDecks(previous:)` expose the existing channels individually.

## Four mixer channels (2026-12-10)
- `DeckID` gains `c` and `d` (channels 3 and 4), plus `number`, `letter`, `defaultSide` and `CaseIterable`. Raw values of `a`/`b` are unchanged, so stored profiles, rules and mod-slot IDs (`deck.a.fader`) still decode. Exhaustive `switch`es over `DeckID` need the new cases.
- New `CrossfaderSide` (`left`, `thru`, `right`). `DeckState.Channel.side` defaults to the deck's natural side (1 and 3 left, 2 and 4 right).
- `DeckState` gains channels `c` and `d`, `subscript(deck:)` and `lookSide(of:)`. `mixPosition` and `transitionActive` now consider all four channels by crossfader side.

## Jog wheel speed (2026-12-10)
- `DeckState.Channel` gains `jog` (signed speed, -1…1) and `jogTime` (seconds of the last movement), plus `jogSpeed(at:)`, which fades the speed to zero 0.2 s after the wheel stops. Additive; existing fields are unchanged.
