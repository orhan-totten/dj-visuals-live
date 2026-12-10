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
## W2 Serato bridge and simulator

- The history integration follows the newest legacy `.session` file across configured `_Serato_` roots. Deck values 1 and 2 map to A and B. Other decks and offline rows retain metadata with an unspecified deck. A track's start time comes from ADAT field 28. Serato DJ 4 installations that only write `master.sqlite` need a separate history source. [Legacy layout and Serato DJ 4 history](https://github.com/ben-xo/sslscrobbler)
- Deck audibility is play state × channel fader × crossfader curve. The model exposes the raw crossfader and the normalized audible gain ratio. Near ties retain the prior live deck. The eight-beat rule fires once per load after an uninterrupted lead, with immediate newest-track fallback when a usable controller is absent.
- Controller profiles use zero-based MIDI channels and the coarse CC for controls that send paired CCs. Pad addresses cover the unshifted Hot Cue mode. A Play button press is an inferred transport toggle. The learn wizard can replace any binding and calibrate its range and direction. The Rane One table uses provisional inMusic-style addresses because a published Rane One address table was unavailable.
- Session tags take precedence. Missing standard metadata is filled from the audio file. Artwork, cue positions and beatgrid markers are read on demand from the current track. Crate membership is absent from the documented legacy history fields. The per-deck audio deliverable is a report with a proposed default-off flag.
## W3 render core

- Each output keeps its own frame graph and temporal history. Program and Preview are independent looks. A Take blends their scene composites before global FX. The output owner can mirror a single Program frame to additional sinks.
- Deck blends interpolate from pure A through the selected blend to pure B. In live-deck mode the configured scene transition follows live-deck updates. Crossfader mode uses the raw fader with an optional curve and inversion.
- Scenes declare their render target pixel format when registered. The default is linear RGBA16Float. Canvas media explicitly opts out of histogram exposure. Overlay textures and extracted palettes arrive through the render API from the owning media and UI workstreams.
- The limiter evaluates the final candidate, including overlays and fades, so either can be held when they exceed the exposure-change rate. Strict limits detected large changes to one every 334 ms. Standard uses a larger area and delta threshold. The output remains on the last presented drawable during a watchdog restart.
- Scene and overlay authoring, media-frame palette extraction and artwork selection are supplied by W4, W5 and W7. The renderer accepts their textures and palette colours through its input contracts.
## W4a asset scenes

- Keep the Phase 0 `FrameContext` ABI. The compositor supplies the mode as a choice in `AssetSceneInput.mode` and aliases or binds textures through the scene's named slots. Scenes read the context on the render thread. The global chain owner applies Canvas's FX-chain mix using the dry scene output and the post-FX frame. Canvas applies its own effect mix and swipe before that chain.
- Canvas fit interpolates between cover and contain. Swipe at zero puts the effect across the frame, and at one shows the plain source across the frame. The plain source retains its kick response. Temporal Canvas modes use bounded, downsampled source history in the same command queue as the scene. Source selection, output size or history mode changes reset that history.
- Deck Split defaults to the derived mix position. The deck-level option normalizes playing channel faders and uses the mix position when neither playing channel contributes.
## W4b — Generative and utility scenes

- Use the frozen `VisualScene` contract. W3 can register the types in `W4bScenes.types`, precompile the library with `W4bScenes.makeLibrary(device:)`, and lower `W4bQualityAdjustable.quality` independently of the render scale. Shader source lives with the scenes so the Phase 0 package manifest needs no resource changes.
- Resolve scene slots by name into `FrameContext.assets`: `logo` is the Growth alpha mask, `spectrum` is a one-row texture of normalized magnitudes in ascending frequency, and `waveform` is a one-row RG texture of signed, normalized left/right samples. Forward the selected Meters mode as `params["mode"] = .choice(mode)`. Missing spectrum data falls back to the measured band levels. Missing waveform data leaves the graticule visible.
- Meters uses measured signals independently of React. Solid stays spatially uniform and shifts its palette position on kicks. Strobe uses the selected beat subdivision, with a local three-pulse-per-second ceiling before the program flash limiter. Black is an immediate opaque black cue with no scene sliders or audio modulation. Its fade is controlled by the output transition.
## W5 Assets & Media

- A single-file asset ID is the SHA-256 of its bytes. Asset groups hash the ordered member names, lengths and bytes, using a separate domain per group type. A sequence is a flat folder of images in natural filename order. Its default is 30 fps and the importer accepts an explicit frame rate.
- Managed copies are the default. References retain a local path for use in an unrestricted macOS app session. The watch folder is opt-in and imports files after two matching scans, so there is no dependency on a particular OneDrive path.
- Palette sampling uses sRGB and alpha-aware Lab clustering, ordered from darkest to lightest. A fully transparent image has no palette. Routing inspects sampled pixel opacity and directs transparent images to Emblem.
- Video playback uses an AVFoundation sample reader and a Core Video Metal texture cache for native codecs. A sample reader gives the playback clock explicit control over forward and reverse timestamps. HAP uses the vendored Vidvox decoder on compressed samples and BC textures where available. A bounded decode window and a separately pre-rolled loop start keep file I/O off the render thread.
- Beat sync uses a continuous four-beats-per-bar position supplied by the caller, with host-time and BPM fallback. Kick and drop events use the same one-shot retrigger input. Moving past the end in play-once mode holds the last frame.
## W6 — Control, MIDI, Modulation and Presets

- Modulation sources use stable string IDs in the existing ModSlot schema. Amount is a signed fraction of the destination range. React scales modulation depth and Decay scales release time using their base values. Macro links also read base values, so links can be evaluated in any order.
- Quantized hits retain their strongest pending velocity until the next beat boundary. Quantized follow slots sample on the boundary. Both respond immediately when tempo is unavailable. A frame can supply a batch of events alongside the latest event in SignalBus.
## W7 — App UI and Outputs

- Use 1440 × 900 as the default control size and keep all regions available at 1280 × 800. The single-display default is a corner output window. Saved outputs are keyed by stable display UUID and reconnect with their prior assignment and settings.
- Program monitoring and Syphon consume completed Metal textures. The local Syphon transport is vendored from the upstream Metal-capable revision under its licence. Fixed resolutions refer to emitted frame size. Display presentation fits that raster to the display without stretching it a second time.
- Start recorder timing with the first submitted video frame. Use a center crop and retain exact, even-sized aspect dimensions. Captured PCM enters separately with a monotonic timestamp so the audio workstream can supply the same capture stream without file I/O on its callback.

## Flash limiter intervenes by dimming, judged on regions (integration, 2026-12-09)

The first limiter froze the whole output on the previous frame whenever 4% of 32×18 tiles changed
luminance by 4.5%, compared against an anchor that never followed motion. Ordinary motion and kick
pulses tripped it constantly, so Program updated only about three times a second, and users turned it off.
Now:
- A luminance transition is a same-direction change of ≥10% (Strict) / ≥20% (Standard) relative luminance,
  averaged over 8×6 regions, covering ≥10% / ≥25% of the frame. The anchor follows gradual change (τ = 0.2 s).
- Budget per sliding second follows WCAG 2.3.1 (3 flashes = 6 transitions): Strict 5, Standard 6.
  Saturated-red transitions are held to 3 / 4 per second at tile level.
- Over budget, each tile's luminance is scaled back toward its anchor, so motion continues. Only red-flash
  tiles hold the previous output.
- Turning the limiter off asks for confirmation, and each launch reminds the user while it stays off (§15).

## OOSim CLI scope and simulator history location (integration)

- `oosim` writes the fake session to Application Support/OnOneVisuals/Simulator/_Serato_ rather than
  ~/Music/_Serato_, and the app always tails that root as well. Zero setup, and a later real Serato
  install never finds fake history.
- Controller moves are sent from a CoreMIDI virtual source named after the profile, so the app's
  normal auto-detect path is exercised end to end.
- Not built: a Link peer (no Link SDK vendored yet) and audio playback into the analysis path.

## Release signing

- scripts/sign.sh picks Developer ID Application, else Apple Development, else ad hoc. A stable
  identity keeps macOS microphone/audio-capture permission across rebuilds. CI stays ad hoc.
- scripts/release.sh notarises only with a Developer ID certificate and NOTARY_PROFILE.

## Denon DJ MC7000 profile
MIDI addresses come from the published Mixxx mapping (Denon-MC7000.midi.xml): mixer CCs on channels 1–2 (fader 0x1C, EQ 0x17–0x19, filter 0x1A, pitch MSB 0x09), crossfader CC 0x08 on channel 16, play note 0x00, pads notes 0x14–0x1B on channels 5–6, load notes 0x02/0x03 on channel 16. Only mixer channels 1 and 2 drive decks A and B, because the deck model has two decks. Marked unverified until tried on hardware.

## Custom 3D models
Models import through Model I/O (USDZ, USD/USDA/USDC, OBJ, STL, PLY, Alembic), so no third-party parser is needed; glTF/GLB is not read by Model I/O and users convert it to USDZ first. Import flattens every mesh in the file with its transforms into one triangle list, capped at 400k triangles to keep shatter/dust/voxel real time, and draws a flat-shaded Core Graphics thumbnail so import needs no GPU. A look stores the model in `scene.assets["model"]`; the session builds the GPU `ObjectMesh` on a background task and hands it to the renderer in `RenderState.meshes`, and `LookGraph` passes it to the existing Object scene, which falls back to its built-in shape until the mesh is ready. Materials and textures are not used: the Object scene colours the model from the look's palette so it matches the show.

## Render frame rate
The render loop used to follow the fastest display (120 Hz on ProMotion), which drains a laptop battery. It now defaults to 30 fps, with 24, 60 and "Match display" in Settings → Outputs. The rate is capped at the display's maximum, and adaptive resolution only steps down when the loop falls below 90% of the chosen rate. Media playback and recording use timestamps, so they keep correct speed at any rate.

## All Mac audio input
Besides tapping Serato DJ Pro alone, the inputs list offers "All Mac audio": a Core Audio global process tap (`CATapDescription(stereoGlobalTapButExcludeProcesses:)`, excluding this app) on a private aggregate device. It hears any app on any output device, including laptop speakers and headphones, with no loopback driver. It uses the same Screen & System Audio Recording permission as the Serato tap, not the microphone permission.

## Band meters and hit detection tuned for rap, R&B and afrobeats
The old meters stretched each band's last 8 s (10th–90th percentile) to 0–1, so in a quiet passage or between songs the noise filled the whole range and "bass only" still pulsed. Each band now has a `BandMeter`: a 21 dB window under a reference that is the louder of the band's own held loud level (90th percentile over 8 s, slow release) and the mix's held level plus the band's usual offset. Noise sits far under that, so it reads near zero, and a quieter section reads lower than a loud one instead of being re-stretched.

Bands use steep (24–48 dB/oct) filters so neighbours stop bleeding: sub 20–60 Hz, bass 40–250 Hz (808s and afrobeats bass live at 40–60 Hz), low-mid 250–500 Hz, presence 2–6 kHz. The vocal band reads only the centre of the stereo image: 300–3400 Hz of mid minus side, holding the lowest value over ~85 ms so a snare or clap hit does not read as a voice. Wide pads and stereo synths are mostly ignored.

Kick detection was rebuilt against synthetic grooves in `GenreGrooveTests` and `BandAccuracyTests`: trap with sustained 808s, glides and hat rolls; afrobeats with syncopated kicks under a round bass and shakers; R&B with soft, clickless kicks over a held sub; plus a legato bassline and a house groove. A hit is a rise of at least 7.5 dB in ~8 ms that also beats anything 13–35 ms earlier and reaches half of recent kicks. It is checked in two bands: 50–120 Hz, and 90–180 Hz, where a kick's pitch drop starts and which still stands out over a loud 808. The thresholds came from a sweep over all grooves; the chosen values give every kick and no false kicks in each of them. Known limit: in a four-on-the-floor house groove, an offbeat bass with a ~5 ms attack can still read as a kick.

Snares and claps are judged against everything above 200 Hz instead of the whole mix, so a loud 808 no longer hides them. A snare onset is confirmed only if the 1.5–5 kHz crack is still sounding 5–8 ms later, which rejects a kick's beater click. The event is still stamped at the onset.

## Getting the output onto another screen
Displays are re-read whenever macOS reports a screen change, not just at launch, so a TV, projector or AirPlay display connected mid-show appears in Outputs. If the only output is a window beside the controls when a screen is connected, the show moves to the new screen, full screen. New outputs on any screen other than the control screen default to full screen. Windowed outputs are borderless, so dragging anywhere on one moves it; dropping it on another screen moves the output there, full screen, with the same settings. Outputs also has a Full screen switch per screen.

## Pioneer DDJ-REV5, DDJ-REV7, XDJ-RX3 and DJM-900NXS2 profiles
Addresses come from Pioneer DJ / AlphaTheta's own MIDI message lists: DDJ-REV5 (E1), DDJ-REV7 (E2), XDJ-RX3 and DJM-900NXS2 (v1.00). All four are marked unverified until tried on hardware.
- DDJ-REV5 / REV7 use the usual Pioneer controller layout: deck CCs on channels 1–2 (fader 19, EQ hi/mid/low 7/11/15, tempo 0), filter CC 23/24 and crossfader CC 31 on channel 7, play note 11, load notes 70/71 on channel 7, performance pads on channels 8/10. The REV5 platter touch is note 13. The REV7 has a motorised platter that sends no touch message, so it has no jogTouch binding.
- "RX3" is taken to mean the XDJ-RX3 (Pioneer has no DDJ-RX3). Its mixer sends on channel 5 with DJM numbering (crossfader 11, faders 17/18, EQ 2–4 and 7–9, colour 5/10); decks 1–2 on channels 1–2 (play note 0, touch note 32, load note 81, tempo CC 0); pads on channels 6/7.
- DJM-900NXS2: a mixer only, on its default MIDI channel 1. Mixer channels 1 and 2 drive decks A and B (the deck model has two decks); the Color knob maps to filter. No play or pad controls exist on it. The DJM-A9 (2022) is Pioneer's current flagship club mixer; the 900NXS2 is its predecessor and still the most common install next to CDJs.
- Fixed the pad notes in ddj-rev1, ddj-flx4, ddj-sb3 and ddj-1000srt: in hot-cue mode pads 1–8 are notes 0–7 (the official REV1 list confirms this), not 0, 16, 32 … (which are pad 1 in each pad mode). Deck 2 pads on the SB3 and 1000SRT moved to channel 10, matching every Pioneer list checked (channel 9 is deck 1 with shift).

## 3D models as emblems, and choosing what a library tile does
- A 3D model can be added as an emblem. Each model emblem is drawn by its own Object scene with a see-through background onto a 768×768 square once per frame (shared by Program and Preview), then laid over the look by the normal emblem compositor, so position, size and opacity work like any logo. It spins at the emblem's own Spin and Tilt, uses the look's palette (resolved exactly as the frame graph does, so an empty palette gets the built-in one) and pulses with the kick.
- Clicking an asset tile now opens a small menu of what to do with it (canvas or emblem; 3D object or spinning 3D emblem) instead of guessing from transparency. Right-click keeps the same choices plus delete. Importing still applies new media straight away.

## Flash limiter: Standard means Standard (2026-12-10)
The app mapped every policy except Off to the Strict limiter, so choosing Standard changed nothing. `FlashPolicy.limitMode` now maps Strict, Standard and Off one to one; the shader already implemented both budgets.

## Logos and text are drawn inside the frame graph (2026-12-10)
Emblems used to be blitted over the finished frame, after the flash limiter, so a logo pulsing on the kick was never limited. Logos and text are now `RenderOverlay`s inside the graph: they pass the limiter, freeze and blackout like the rest of the picture, and text can sit "inside the visuals" (refracted, before mirror/lens) or under trails and colour (skip-lens) as well as on top. A logo keeps its shape: its overlay size is the fraction of the frame it may fill, scaled by its aspect. Clean outputs render the program look through their own graph with `assignment = .clean`, so they keep their own trails instead of sharing the Scene A/B graph. `RenderOverlay` gained `premultiplied` (default false, so existing callers are unchanged).

## Text layers (2026-12-10)
- A text layer is the existing `Look.Overlay(kind: .text)`: lines in `text` (one per row), the rest in `params` (`.choice` for font, motion, entrance, colour, layer and react source; `.toggle` for outline and shadow; scalars for position, size, spacing, opacity and react). No OOCore change. Up to 4 per look.
- Each line is drawn once with Core Text into an 8-bit coverage atlas on a background queue, with a box per visible glyph. Per frame, `TextAnimator` (pure, tested) turns the boxes and the music into letter quads and `TextOverlayRenderer` draws them instanced into a premultiplied overlay. The render queue never waits for a raster; the previous line stays up until the new one is ready.
- Motions (our own): steady, rise, spell (a letter per kick, and at least one every 0.6 s so it never stalls in silence), stack, sweep, ring, wave, jolt. Entrances: cut, fade, spring, slide. Colour: white, palette colour, palette per letter, palette flowing.
- Fonts: every family Core Text lists on the Mac, plus TTF/OTF/TTC/OTC files imported into the library as `font` assets. Imported fonts are registered for this process only. No fonts are bundled yet; an OFL display set can be added under ThirdParty with its licences.
- Live fields `{artist}`, `{title}`, `{track}`, `{bpm}`, `{time}` are filled in by the session once a second and read by the renderer; a line containing a field is re-rastered only when its value changes.
- `]` / `[` step every multi-line text layer in both Preview and Program, because changing a caption mid-show is a show action, not an edit.

## Audio taps follow the Mac's output device (2026-12-10)
Plugging in headphones (or AirPods connecting) moves macOS's sound to a new output device, and the tap built at start heard nothing from then on: capture was rebuilt only when the tapped process changed or the aggregate's nominal rate changed. The 0.5 s monitor now also rebuilds a tap session when the default output device changes or the tap's own format rate changes (`HALCaptureSession.isStale`). The aggregate stays tap-only on purpose: adding the output device as a sub-device would open a Bluetooth headset's microphone and drop AirPods into call quality.

## Four mixer channels (2026-12-10)
- Decks are mixer channels 1–4 (`DeckID.a`…`.d`). Each has a crossfader side: 1 and 3 left, 2 and 4 right by default, changed by a profile's `crossfaderAssign` control (low = left, middle = THRU, high = right; direction unverified on hardware). A THRU channel bypasses the crossfader and drives the look of its natural side.
- The live channel is the loudest audible one (play × fader × side gain), held while within 0.02 of the loudest. `mixPosition` is right-side gain over left + right; `transitionActive` means two or more channels are audible.
- A profile with faders on two or more channels runs the deck model even without play controls. Channels with a fader but no play control (CDJs into a club mixer) count as always playing, so the fader decides. Before this, the DJM-900NXS2 profile never produced a live channel.
- The DJM-900NXS2 profile adds channel 3/4 faders (CC 19/20) and crossfader assign for channels 1–4 (CC 65–68). Source: Pioneer's DJM-900SRT MIDI assignment map, whose channel 1/2 numbers match this profile exactly. Its channel 3/4 EQ and colour numbers are irregular in the extracted table (CH3 HI 14 / MID 15 / LOW 21, CH4 HI 81 / MID 92 / LOW 82), so they are left out until checked on a mixer. The MC7000 and DDJ-1000SRT profiles still map channels 1–2 only.
- Serato history rows for decks 3 and 4 map to channels C and D. Channels 3 and 4 appear in the deck meters once used.

## Phone/iPad preset remote: the one network exception (2026-12-10)
- The rule is "no network at runtime". The remote is the single, deliberate exception, asked for by the user: off by default, turned on in the Output tab, and it only **listens** on the local network. The app still makes no outgoing connections and sends no telemetry.
- No app to install: the Mac serves one self-contained page (no internet fonts, scripts or images) on port 8787, or any free port if that one is taken. `prohibitExpensivePaths` keeps it off cellular and other paid links.
- What it can do is fixed by the server, not the page: list the presets on bank pads plus every user-saved preset (names, favourite, energy, thumbnail), and load one of them by ID. Any other path returns 404. The app checks the ID again on the main actor before loading. There are no settings, effects, blackout, strobe, outputs or file paths.
- Pairing: a six-digit code, carried in the QR code's URL so scanning pairs straight away, and remembered by the phone. Ten wrong codes in a minute lock the API for a minute. "New code" signs out every phone. This is plain HTTP on a trusted local network, so the code stops strangers and mis-taps; it is not encryption. That is acceptable for preset picking and is why the remote cannot do more.
- A tap goes straight to the screen by default (Take, with the usual morph). The setting "Goes to Preview" lets the VJ veto instead.
- If the venue Wi-Fi drops, only the remote stops working; rendering never waits on it. The server runs on its own queue and hands loads to the main actor.

## 3D text (2026-12-10)
- Any font, extruded from its own outlines with CoreText (`OORender/Text/TextMesh.swift`); no font files or meshes ship with the app. Curves are flattened at 0.4% of the font size.
- Caps: well-formed glyphs (separate outlines, holes fully inside) are ear-clipped after bridging holes into the outline. Glyphs whose outlines overlap or cross (Didot's 8 is two overlapping strokes) are cut exactly under the non-zero rule into horizontal slabs. Walls are built only where one side is filled and the other empty, so overlaps grow no inner walls. Tests check cap area against the exact fill for six faces.
- The mesh is drawn by the existing Object scene, so 3D text gets its six looks (solid, shatter, dust, hologram, slices, voxel) and lighting from the palette. A new `ObjectScene.Pose` holds the text facing the audience, with Sway, Swing on the beat, or Spin, instead of the model emblem's tumble. The pose turned two shader constants into uniforms (the old padding slot) and keeps their values when unset.
- 3D text renders into its own box texture sized to the word's shape, then composites like flat text: same layer and stack options, Size means the same letter height, entrances apply.

## Text behind 3D models and logos (2026-12-10)
- Each text layer has a Stack setting. "Behind" draws it before logo and model emblems. When the look's scene is Object, it goes inside the scene, between its backdrop and the model (`ObjectScene.layersBehind`), so the model really passes in front of it. The clean output still shows no text.

## Presets bring their own model (2026-12-10)
- "Keep my media and logo" (Auto tab) also applied to presets loaded by hand, so a pad press kept whichever model, canvas, logos and text were on screen. It now applies only to automatic changes (auto-pilot, track rules, shuffles). A preset you pick yourself (click, pad, MIDI, phone) always loads exactly what was saved.

## Your own palettes (2026-12-10)
- Saved in `Palettes.json`. Make one from hex codes (paste a line of brand guidelines: every hex code is picked up), colour pickers, the current look, or an imported image's colours.
- Scenes expect five colours, darkest first (background) to lightest (highlights). Fewer colours are blended to fill the slots, each brand colour landing exactly; more are thinned evenly, keeping the darkest and lightest. Sorting dark to light is on by default and can be turned off.
- "Shuffle and Auto use only my palettes" keeps a branded night on brand. Logic in `OOAssets/PaletteMaker.swift`, tested there.

## Every slider resets and sticks to neutral (2026-12-10)
- Asked for by the user: all sliders, now and in future, behave like the FX ones. `App/ResettableSlider.swift` shows a reset arrow once the value moves off its default, resets on double-clicking the name or right-click → Reset, and snaps within 4% of the range to the default, either end and any extra stops (modulation Amount also stops at 0).
- Defaults: emblem size ⅓, opacity 1, spin and tilt as before; sensitivity 100%; AV offset 0 ms; take morph 1.5 s; modulation amount 100%, attack and release 0 ms; the auto-pilot timer one minute (on its log scale); text sliders their layer defaults.
- `scripts/ci.sh` fails on a bare `Slider(` in App/, so new sliders can't skip this. AGENTS.md says so too.

## Jog wheels (2026-12-10)
- Jog rotation is a new controller control, `jog`, with two new relative binding types: `relative` (centred on 64; Pioneer) and `twosComplement` (1 forward, 127 back; Numark, Denon, Rane). A jog may have two bindings: the platter top and its outer ring.
- The deck model turns ticks into a signed speed (400 ticks a second is full speed, smoothed while moving) that fades out 0.2 s after the last tick. It never changes the live deck or the mix. Visuals use it through the modulation source "Deck A/B jog spin" (speed either way), so any setting can react to scratches and spins. The deck meters show an arrow while a wheel turns.
- Profile numbers follow each maker's usual layout and are unverified on hardware: Pioneer DDJ-FLX4, SB3, REV1, REV5, 1000SRT and XDJ-RX3 use CC 34 (platter) and CC 33 (ring) on the deck's channel; Numark Mixtrack Pro FX, Rane ONE and Denon MC7000 use CC 6 two's complement. The DDJ-REV7 (motorised platter) and the DJM mixer have no jog mapping. Controller learn does not cover jogs yet.

## 12 o'clock is neutral (2026-12-10)
- Asked for by the user for the Denon MC7000.
- **Controller profiles, every controller:** EQ, filter, pitch and crossfader treat a step and a half either side of the middle as exactly 0.5. A 0–127 knob's detent sends 63 or 64, never 63.5. The rest of the travel is stretched so the ends still read 0 and 1. Channel faders are not centred.
- **Deck EQ and filter as modulation sources** now read their distance from 12 o'clock: 0 at the detent, 1 fully cut or fully boosted. Before, they read 0.5 at rest, so anything they drove was half on all the time.
- **MIDI-learned controls:** a binding can make its middle the setting's default. Left of centre sweeps down to the minimum and right sweeps up to the maximum, with the same dead zone. It is on by default for controls learned while the MC7000 profile is active, and can be toggled on any learned control from its right-click menu ("12 o'clock is the default").
- **MC7000 decks 3 and 4:** faders, EQs, filter, pitch, play, jog touch and jog are mapped on MIDI channels 3 and 4, mirroring decks 1 and 2. Pads and load for decks 3 and 4 are not mapped. Unverified on hardware.
