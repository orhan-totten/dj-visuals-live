# OOSim: rehearse without Serato

`oosim` plays a scripted DJ set into On One Visuals. It writes a fake Serato play history (track
names, genres, BPM) and sends your controller's MIDI from a virtual device, so track rules,
auto-pilot, live-deck detection and controller profiles can all be tried on a laptop with no
Serato and no hardware. Audio still comes from whatever input is selected (play the tracks on
the speakers, or use the Simulator input).

```bash
swift build --package-path Packages/OOSim --product oosim   # or use dist/oosim from scripts/release.sh
oosim run example --speed 4          # the built-in two-track blend, 4x faster
oosim example > my-set.json          # copy the example and edit it
oosim run my-set.json
oosim profiles                       # controllers it can imitate
oosim clear                          # remove the fake history
```

Leave Input → DJ controller on **Auto-detect**: the virtual device is named after the profile
(for example "Pioneer DDJ-FLX4 (OOSim)") and is picked up automatically.

## Scenario format

```json
{ "profile": "ddj-flx4", "bpm": 124, "events": [
  { "at": 0, "load": { "deck": "a", "title": "Night Drive", "artist": "Me", "genre": "House", "bpm": 124 } },
  { "at": 0, "crossfader": 0 },
  { "at": 0, "fader": { "deck": "a", "value": 1 } },
  { "at": 0.2, "play": "a" },
  { "bar": 17, "crossfade": { "to": 1, "seconds": 15 } },
  { "bar": 25, "eq": { "deck": "a", "band": "low", "value": 0 } },
  { "bar": 33, "note": "Deck B alone" }
] }
```

Times are seconds (`at`) or bars at the scenario BPM (`bar`, bar 1 = 0 s). Bands: `low`, `mid`,
`high`, `filter`. The history file is written to
`~/Library/Application Support/OnOneVisuals/Simulator/_Serato_/History/Sessions/oosim.session`,
which the app reads beside the real `~/Music/_Serato_`. Real Serato data is never touched.

Not simulated yet: a Link peer (tempo comes from the kick detector or tap) and audio playback
into the analysis path.
