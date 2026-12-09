# On One Visuals

Live, audio-reactive visuals for DJs, built for **Serato DJ Pro** on Apple Silicon Macs.

On One Visuals listens to your mix, follows the tempo, the kick, the energy and which deck is
live, and drives real-time Metal visuals made from your own photos, logos, GIFs and videos. You
tune looks in a control window and send a clean, full-screen picture to a projector or LED wall
(or to Resolume and OBS over Syphon).

> ⚠️ **Photosensitivity:** the visuals can flash. A flash limiter is on by default (Strict); keep
> it on for public shows and warn your audience.

## Features

- **Listens to the mix:** Serato's audio directly (process tap), an audio interface, loopback or
  the microphone; kick, snare and hat detection, eight frequency bands, build-ups, drops and
  breakdowns. A Sensitivity control calms quiet inputs.
- **Tempo:** Ableton Link when Serato shares it, otherwise locked to the kick, or tap tempo.
- **Knows the decks:** reads Serato's play history for track names, and auto-detects DJ
  controllers (Pioneer DDJ-FLX4, DDJ-REV1, DDJ-SB3, DDJ-1000SRT, Rane One, Numark Mixtrack Pro
  FX, Denon DJ MC7000) so crossfader and faders steer the visuals. Other controllers can be learned.
- **Your media:** photos and videos become backgrounds; logos with transparency become emblems
  you can place, resize and fade.
- **Your 3D models:** import USDZ, USD, OBJ, STL, PLY or Alembic files and they spin and pulse
  with the music as solid, shattered, dust, hologram, sliced or voxel objects. glTF/GLB files
  need converting to USDZ first (Reality Converter or Blender can do it).
- **Scenes and effects:** GPU scenes, kaleidoscope, tiles, twist, spin, lens, bloom, colour
  palettes; every setting can react to the music.
- **Play it live:** Preview and Program monitors with a Take morph, presets on 4×4 pad banks,
  blackout, strobe, freeze and panic, all on the keyboard or MIDI.
- **Auto-pilot:** changes looks every N bars, on a timer, on track change or on a drop, matching
  the energy of the music. Track rules load looks for particular tracks, artists or genres.
- **Outputs:** full-screen output windows per display, Syphon, recording.

## Download

Get the latest `OnOneVisuals-*.zip` from [Releases](../../releases), unzip it and move
**OnOneVisuals.app** to Applications.

The app is not notarised by Apple yet, so the first time macOS will refuse to open it. Open
**System Settings → Privacy & Security**, scroll to the message about On One Visuals and click
**Open Anyway**. The first-run guide then walks you through sound, Serato Link, your controller
and media.

**Requirements:** a Mac with Apple silicon, macOS 14.2 or later. Serato DJ Pro is optional; any
audio input works.

## Build from source

Needs Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
scripts/run.sh        # build the Debug app, sign it and open it
scripts/ci.sh         # generate the project, build, run all tests
scripts/release.sh    # Release zip and the oosim tool in dist/
```

## Rehearse without Serato

`oosim` plays a scripted DJ set (track loads, crossfades, fader and EQ moves) into the app with
no Serato and no controller. See [docs/OOSIM.md](docs/OOSIM.md).

## Project layout

`App/` is the SwiftUI app; `Packages/` holds the engine: `OOAudio` (capture and analysis),
`OOTempo`, `OOSerato`, `OOSim`, `OOControl` (keyboard, MIDI, auto-pilot, rules), `OOMod`
(modulation), `OORender` (Metal scenes and effects), `OOAssets`, `OOOutput` and `OOCore`.
The design is in [docs/SPEC.md](docs/SPEC.md).

## Licence

GPL-3.0-or-later. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
