# On One Visuals — Product & Engineering Spec (v1.0)

Working name: **On One Visuals** (code name `OnOneVisuals`).
Status: draft for build hand-off · Date: 2026-12-09

---

## 0. One-paragraph summary

A native macOS (Apple Silicon) VJ application for **live DJ sets played on Serato DJ Pro**. It listens to the mix Serato is playing, understands tempo, beats, bars, energy and which deck is live, and drives real-time GPU visuals built from **our own assets** (photos, logos, video loops, 3D models, fonts, GLSL/ISF shaders). The operator (the DJ or a VJ next to them) tunes looks in a control window and sends a clean full-screen picture to projectors/LED walls (and to Resolume/OBS via Syphon). It takes its feature set from Photism (photism.app), with every producer- or DAW-only feature removed and DJ- and Serato-specific features added.

---

## 1. Research basis: what Photism does, and what we keep

Sources reviewed: @photismapp Instagram (30 most recent posts and reels, plus pinned posts; reels watched for the Rekordbox setup, Limitless image drop and video-in-Limitless), photism.app (home, /plugin, /scenes, /go-limitless, /pricing, /start), and the full Photism manual (sections 1–23).

Photism is an audio-reactive visualizer (VST3/AU plugin, Max for Live device, standalone app, browser app) built on a three.js renderer. Its core ideas are below, with our decision on each.

| # | Photism feature | Decision | Notes for us |
|---|---|---|---|
| 1 | Two windows: control window + clean output window (projector) | **KEEP (core)** | Output window answers only safe keys and shows no UI. |
| 2 | ~38 visual "scenes" (fractals, fluids, particles, meters, stage rig…) | **KEEP (concept)** | Build our **own** scene set (§8). Do not copy Photism's scene names, art or code. |
| 3 | "Limitless": drop photo/video/webcam, ~21 FX modes on your own image | **KEEP (core, top priority)** | This is the "use our own assets" engine → our **Canvas** scene. |
| 4 | Dropped image → 5-colour palette extraction | **KEEP** | |
| 5 | Transparent logo → "emblem" refracted into visuals, up to 4 logos, 3D emblem | **KEEP** | Club and sponsor logos. |
| 6 | 3D model drop (glb/fbx/obj/stl/ply), looks: form/shatter/dust/hologram/slices/voxel | **KEEP** | Use USDZ/GLB via ModelIO/RealityKit importers. |
| 7 | Text layer (DJ name, event name), kick-reactive text looks, custom fonts | **KEEP** (manual lines) | Cut lyric-to-track timing (producer feature). |
| 8 | Five macros: React, Chaos, Trails, Heat, Brightness + Decay | **KEEP (core)** | |
| 9 | Input gain + Input EQ window (react to a band only) | **KEEP** | |
| 10 | Frame transforms: symmetry/kaleido, tiles, twist, slice, spin, hue drift, vignette | **KEEP** | |
| 11 | Lens materials (glass ribs, fan, anamorphic, melt, glitch, pixels, fly-eye) | **KEEP** | |
| 12 | Fade in/out styles (iris, scatter, ink, letterbox, dissolve, focus, resolve) | **KEEP** | Used as blackout/intro transitions. |
| 13 | 24 palettes, palette card | **KEEP** | |
| 14 | "Make any slider react": EQ band / LFO / sidechain, attack/release/amount | **KEEP (core)** | Becomes our **modulation matrix** (§7), with Serato/controller sources added. |
| 15 | Layer: second scene with blend (screen/over/under/mask) | **KEEP** | Extended into deck-aware A/B (§10). |
| 16 | Presets with thumbnails, folders, favourites, 128 slots, morph time | **KEEP (core)** | |
| 17 | Shuffle / randomize scene / randomize look / A-B swap / undo (20) | **KEEP** | Great for live improvisation. |
| 18 | Auto-cycle on timer or every 4/8/16/32 bars, kick-locked | **KEEP (core)** | Bars come from Ableton Link with Serato (§5). |
| 19 | MIDI learn for any slider, scene/preset triggers, program change → slot, game controller | **KEEP (core)** | Plus listening to the DJ's own Serato controller. |
| 20 | Syphon output, fixed output sizes, multiple windows/outputs | **KEEP** | Add NDI as an optional extra. |
| 21 | Webcam as source (camera into Limitless) | **KEEP** | Crowd and DJ cam. |
| 22 | Mouse-follow scenes, pointer via MIDI XY | **KEEP (low priority)** | |
| 23 | System-audio capture ("listen to what's playing") | **KEEP (core)** | Done per-app: tap the Serato process only. |
| 24 | Record take (MP4 with audio), stills | **KEEP (P2)** | Record the set's program output for socials. Simplified. |
| 25 | Photosensitivity guidance | **KEEP + IMPROVE** | Add a real flash limiter (Photism has none). |
| 26 | Debug overlay (fps, bands) | **KEEP** | Control window only. |
| 27 | Scene packs (.photismpack) | **KEEP (as asset packs)** | Our own pack format (§9.6). |
| 28 | Shader scene with code panel | **KEEP** | Plus ISF import, so we can use existing shaders. |
| 29 | VST3 / AU plugin, Max for Live device | **CUT** | Producer/DAW only. |
| 30 | DAW host-parameter automation, arrangement lanes, lane editor, REC automation pass | **CUT** | Producer only. |
| 31 | Track mode: load an mp3 and play it inside the app, waveform, scrubbing | **CUT** | Serato plays the music. |
| 32 | Offline export/render of a track to MP4 (bounce) | **CUT** | Producer/content-creator only. |
| 33 | Recording that starts/stops with the DAW transport | **CUT** | |
| 34 | Photism Sidechain plugin (per-DAW-track kick/snare/etc.) | **CUT → REPLACED** | Replaced by in-app stem-ish band detectors and optional per-deck audio (§5.5). |
| 35 | Lyrics row synced to a loaded track | **CUT** | Manual next-line via MIDI stays. |
| 36 | "Video as the track" (video with sound drives timeline) | **CUT** | |
| 37 | Browser/web version, Windows/Spout | **CUT** | macOS Apple Silicon only. |
| 38 | "For socials" 9:16 reel presets, HDR take settings | **CUT to minimal** | Keep an aspect option on the recorder only. |

---

## 2. Users, context and the live workflow

**Users:** the DJ (hands mostly on the Serato controller) and optionally a VJ/operator on the same laptop or a second Mac.

**Venue context:** dark club, projector or LED wall over HDMI/USB-C, or a feed into a venue Resolume/OBS. Sets last 1–6 hours with no crashes, no beachballs and no UI on the output.

**Typical night:**
1. Before the gig, prep looks at home: drop in our photos, logos and loops; build presets; tag tracks or crates with looks; assign MIDI.
2. At the venue: open Serato, open On One Visuals, put the output on the projector. The app finds Serato's audio, locks to Link tempo, and the controller is detected.
3. During the set the visuals follow the mix on their own (auto-cycle on phrase boundaries, track-change transitions, crossfader-aware A/B). The DJ or VJ steps in with pads: drop hits, blackout, strobe, logo flash, change look.
4. After the set: optionally save the recorded program output.

**Design principle:** *zero-touch should look good; every touch should be instant.*

---

## 3. Platform and technology

| Area | Choice | Why |
|---|---|---|
| OS / CPU | macOS 14.2+ (target 15+), Apple Silicon only (arm64) | Core Audio process taps need 14.2; Metal 3 |
| Language | Swift 6 (strict concurrency), C++ only where needed (Link SDK) | |
| UI | SwiftUI control window + AppKit for output windows (`NSWindow` per display) | |
| Rendering | **Metal** (MTKView / CAMetalLayer), Metal Shading Language, compute + render pipelines | Low latency, 60–120 fps on M-series |
| Video decode | AVFoundation + VideoToolbox (`AVPlayerItemVideoOutput` → `CVMetalTextureCache`); **HAP** codec via an open HAP decoder for VJ loops | H.264, HEVC (incl. alpha), ProRes (incl. 4444 alpha), HAP/HAP-Q/HAP-Alpha |
| Audio capture | Core Audio **process tap** (`CATapDescription`, `AudioHardwareCreateProcessTap`) on the Serato process; fallback to any input device | |
| DSP | Accelerate/vDSP FFT | |
| Tempo / phase | **Ableton Link SDK** (C++; bridged) | Serato DJ Pro supports Link |
| MIDI | CoreMIDI (multiple clients can listen to the same controller alongside Serato) | |
| Game controllers | GameController.framework | |
| Video out to other apps | **Syphon** (Syphon-Framework, BSD); NDI optional (P3, SDK licence) | |
| 3D import | ModelIO (obj/stl/ply/usdz) + a glTF/GLB loader (e.g. GLTFKit2); FBX → ask user to convert (P3) | |
| Persistence | JSON documents + asset store folder in `~/Library/Application Support/OnOneVisuals/` | |
| Build | XcodeGen `project.yml` → `.xcodeproj`; core modules as local Swift packages so `swift test` runs headless | |
| Licensing note | Ableton Link is GPLv2 or a commercial licence. Fine for internal/private use; **flag before any public distribution.** | |

---

## 4. Architecture

```
┌──────────────────────── App process ────────────────────────────┐
│                                                                 │
│  Inputs                     Brain                  Render       │
│  ───────                    ─────                  ──────       │
│  AudioCapture ──► AudioAnalysis ──► SignalBus ──► ModEngine ──► │
│  (process tap /   (FFT, bands,     (typed, time-   (matrix of  │
│   input device)    onsets, energy)  stamped values)  sources→   │
│  LinkClock ─────────────────────►    ▲               params)    │
│  SeratoBridge ──(deck state, now-    │                  │       │
│   playing, controller MIDI)──────────┘                  ▼       │
│  MIDI/GameCtl ──► ControlRouter ──► LookState ──► Compositor ──►│──► Output windows
│                                     (presets,      (scenes A/B,  │──► Syphon / NDI
│  AssetLibrary ─────────────────────► rules)         layers, FX,  │──► Recorder
│                                                     overlays)    │
│  Control UI (SwiftUI) ◄──────────── observes LookState/SignalBus │
└─────────────────────────────────────────────────────────────────┘
```

### 4.1 Modules (each a Swift package target with its own tests)

| Module | Responsibility |
|---|---|
| `OOCore` | Shared types: `ParamID`, `ParamValue`, `Look`, `Preset`, `SignalSample`, clock and time utilities, logging. No dependencies. |
| `OOAudio` | Device enumeration, process tap, ring buffer, analysis (§6). Publishes into `SignalBus` at ≥ 200 Hz. |
| `OOTempo` | Link session wrapper, internal beat tracker fallback, tap tempo, bar/phrase counter. |
| `OOSerato` | Serato process detection, history-session tailer, metadata reader, controller MIDI profiles, deck-state model (§5). |
| `OOControl` | MIDI learn, CoreMIDI routing, GameController, keyboard map, action system (`Action` enum, undo stack). |
| `OOMod` | Modulation matrix, envelopes, LFOs, smoothing, randomizers. |
| `OORender` | Metal device, frame graph, scene protocol, built-in scenes, FX chain, overlays, palette system, flash limiter. |
| `OOAssets` | Import, thumbnailing, palette extraction, media store, packs, ISF parser. |
| `OOOutput` | Output windows per display, Syphon server(s), recorder, optional NDI. |
| `OOApp` | SwiftUI app, control window, browsers, inspector, settings, onboarding, persistence glue. |
| `OOSim` | **Simulators for development without Serato or a club**: fake Serato (plays an audio file into the analysis path, emits Link beats, fake deck/fader MIDI, writes fake history session files). Required because Serato is not installed on the dev machine. |

### 4.2 Threads

- **Audio thread** (real-time): capture, then a lock-free ring buffer. No allocation and no locks.
- **Analysis thread**: FFT and features at 1024/512 hop (48 kHz ⇒ ~94 Hz frames) plus a fast onset path (128-sample hop). Writes atomics/triple buffer to `SignalBus`.
- **Render thread**: `CVDisplayLink`/`CAMetalDisplayLink` per output, reading the latest `SignalBus` snapshot with timestamp compensation.
- **Main thread**: UI only. Never blocks render.

### 4.3 Latency budget

Audio-to-photon target **≤ 40 ms** (capture 5–10 ms + analysis ≤ 6 ms + render 1 frame + display). Provide a user **AV offset** slider (−100…+200 ms), because projectors add lag; Link beat phase can be *predicted* so it can lead the audio.

---

## 5. Serato DJ Pro integration

Serato has **no public real-time API**. We integrate through five independent layers. Each one degrades gracefully, and the app must work with layer 1 alone.

### 5.1 Layer 1: audio (REQUIRED)

- **Primary: process tap.** Detect a running Serato DJ Pro (`bundle id` starting `com.serato.`, process name `Serato DJ Pro`). Create a `CATapDescription` stereo-mixdown tap of that process (private, non-muting) and an aggregate device to read it. Needs `NSAudioCaptureUsageDescription`; handle denied permission with a clear fix-it screen. Re-attach automatically if Serato restarts.
- **Fallback A:** any Core Audio input device (audio interface fed from the mixer's booth/record out; built-in mic as a last resort).
- **Fallback B:** loopback devices (BlackHole, Loopback) are listed like inputs.
- UI: a source picker with a live level meter for each source and a "Serato detected ✓" badge.
- Input gain and an auto-gain (AGC) toggle with slow release, because club levels vary wildly.

### 5.2 Layer 2: tempo and phase via Ableton Link (STRONGLY RECOMMENDED)

- Join the Link session (no network needed on the same machine). Serato's **Link** button must be on; the onboarding shows how: *Setup → DJ Preferences → enable Sync + Snap to Beatgrid, then click Link*.
- Read `tempo`, `beat`, `phase` at quantum 4 (bar) every frame. Derive **beat**, **bar**, **phrase (8/16/32 bars)** counters.
- If Link has no peers, fall back to the **internal beat tracker** (onset autocorrelation + phase-locked loop on the kick band), then **tap tempo** (key `T` / a MIDI pad). The UI shows the tempo source: `LINK` / `AUTO` / `TAP`.
- Phrase counter reset: pad/key "downbeat now" re-aligns bar 1 (DJs often mix on phrase).

### 5.3 Layer 3: controller listening (deck state, mix state)

CoreMIDI lets us read the DJ's controller (e.g. Pioneer DDJ, Rane, Numark, Reloop) **at the same time as Serato**.
- **Controller profiles** (JSON) map incoming MIDI to semantic signals: `deck[n].play`, `deck[n].channelFader`, `deck[n].eqLow/Mid/High`, `deck[n].filter`, `crossfader`, `deck[n].pad[k]`, `deck[n].loadTrack`, `deck[n].jogTouch`, `deck[n].pitch`.
- Ship profiles for **Pioneer DDJ-FLX4, DDJ-SB3, DDJ-REV1, DDJ-1000SRT, Rane One, Numark Mixtrack Pro FX, Denon DJ MC7000**, plus a **"Learn my controller" wizard**: "move crossfader fully left… right", "move deck 1 fader…", and so on.
- Derived signals: `liveDeck` (which deck is audible, from faders × crossfader curve × play state), `mixPosition` 0…1 (A→B), `transitionActive` (both decks audible), `filterSweep` (DJ filter knob = great visual modulator), `eqKill` events (bass kill or bass swap is a classic "drop" cue).
- These signals are **mod sources** (§7) and **rule triggers** (§11.4).
- Optional (spike): Serato DJ Pro **MIDI output** (LED feedback) to a virtual port (IAC). If the user maps a virtual "Serato → Visuals" MIDI device in Serato with output lighting on, we read play/cue/sync states from it. Document as advanced; not required.

### 5.4 Layer 4: now-playing metadata

- Tail Serato's history: `~/Music/_Serato_/History/Sessions/*.session` (binary chunked format, reverse-engineered; see the open-source `sslscrobbler` and `seratoparser` projects for the layout). Updated when tracks load/eject/play. Also support `_Serato_` folders on external drives (user-configurable list).
- Parse `title, artist, album, genre, bpm, key, comment, grouping, file path, deck, start time`.
- When a file path is known, read Serato's ID3/MP4 `GEOB` tags from the audio file (`Serato Markers2` for cue names and colours, `Serato BeatGrid`) and standard tags (genre, comment, artwork).
- **Album artwork** of the now-playing track is available as an asset (it can feed Canvas or the palette automatically, opt-in).
- Expose `nowPlaying[deck]` and `trackChanged(deck)` events. A **track becomes "live"** when its deck is playing *and* is the `liveDeck` for ≥ N beats (configurable, default 8). Without controller data, the newest session entry counts as live.
- Robust to Serato versions: the parser must not crash on unknown chunks. Log and skip.

### 5.5 Layer 5: per-deck audio (SPIKE, optional)

- If Serato runs with an external mixer/interface that exposes separate deck outputs (external mixer mode), attempt a **device-stream tap** of those channels (`CATapDescription` with `deviceUID` + `stream`) or let the user pick a multichannel input and assign channels 1-2 → Deck A, 3-4 → Deck B.
- With per-deck audio, each deck gets its own analysis, so Deck A's look reacts to Deck A only during transitions.
- Deliverable for this layer is a spike report + feature flag; it must not block v1.

### 5.6 Serato simulator (`OOSim`), required for development and CI

- Plays 1–2 audio files (Deck A/B) with a simulated crossfader, outputs into the analysis path as if from a process tap.
- Runs a local Link peer at a given BPM (Link SDK can host a session).
- Emits virtual-MIDI controller messages from a script (JSON timeline: "t=32s crossfader→0.5").
- Writes synthetic `.session` files with the real chunk layout (fixtures included in tests).

---

## 6. Audio analysis

All features are normalised 0…1 with adaptive range (rolling percentile), plus raw values for meters.

| Feature | Detail |
|---|---|
| Level | RMS, peak, LUFS-short (for AGC) |
| Bands | sub (20–60 Hz), kick (50–120), bass (60–250), low-mid (250–500), snare body (150–250 + 1.5–5 kHz crack), vocal (200 Hz–4 kHz), presence (2–6 kHz), hats/air (6–16 kHz). Also a user **Input EQ window** (any range). |
| Onsets | Kick, snare/clap, hat detectors (band-limited spectral flux + adaptive threshold), each with velocity. Max 3 snare-flash events/sec (safety). |
| Spectral | Centroid (brightness), flatness (noise vs tone), flux, 32-bin log spectrum for meters, 512-bin spectrum for waterfall |
| Stereo | Correlation, width (for vector/goniometer scenes) |
| Structure | **Energy trend** (slope over 8/16 bars) → `build` 0…1; **drop detector** (sudden return of kick+sub after ≥ 4 bars of low sub energy, or a bass-swap/EQ-kill release from controller) → `drop` event; **breakdown** (sub energy < threshold for ≥ 2 bars) → `breakdown` state; **silence** (> 2 s below −50 dBFS) → hold/ambient mode |
| Tempo | From `OOTempo` (Link/auto/tap): bpm, beat phase, bar phase, phrase index |

Unit tests use fixture WAVs (generated click tracks, sine sweeps, kick loops) with known onset times (±10 ms tolerance) and BPM.

---

## 7. Modulation system ("make anything react")

Every continuous parameter in the app (macros, FX, scene sliders, overlay properties, layer opacity…) is a `Param` with `default, min, max, curve, smoothing`. Any param can have **up to 4 modulation slots**.

**Sources:**
- Audio: any band level, any onset (trigger → envelope), spectral centroid, energy, build, custom Input EQ window
- Tempo: beat-synced LFO (shapes: sine, triangle, saw up/down, square, random S&H, smooth random; rates 1/16 → 32 bars), free LFO (Hz)
- Structure events: drop, breakdown start/end, phrase start, track change
- Serato/controller: crossfader, mixPosition, channel fader n, filter knob n, EQ n, play state n, jog touch
- MIDI CC (learned), game controller axes
- Constant (for macro links)

**Per-slot settings:** `mode` (hit → AR envelope / follow level), `attack ms`, `release ms`, `amount` (−100…+100%), `curve` (lin/exp/log/s-curve), `quantize to beat` (bool).

**UI:** a small "≈" button on each slider opens the mod popover with a live scope that shows the source and the resulting value (as in Photism). Learned/modulated sliders show a coloured ring.

**Macros:** React (global mod depth multiplier), Chaos, Trails, Heat (bloom/flash), Brightness (exposure offset 0.6×–2.4× over auto-exposure), Decay (global release scaler). These six are always visible in the performance strip.

---

## 8. Render engine and scenes

### 8.1 Frame graph (per output, per frame)

```
Scene A ─┐                      ┌─ Overlays (logos, text, 3D emblem) ─┐
         ├─ Deck/Layer blend ─► Global FX chain ─────────────────────►├─ Flash limiter ─► Fade/Blackout ─► Output
Scene B ─┘                      └──────────────────────────────────────┘
```

- Internal render at a configurable scale (50–100%, plus auto-scale to hold the target fps). The output resolution comes from the output window size or a fixed size.
- **Auto-exposure** (histogram-based, slow) keeps scenes from clipping or going muddy. Media in Canvas bypasses it by default.
- Feedback buffers (trails) persist across scene changes so transitions carry the motion.
- Scene transitions: **crossfade** (default 3 s across scenes, 1.5 s within a scene), **cut on beat**, or **transition shaders** (wipe, luma-key dissolve, zoom-through, glitch-cut, iris). Morph time for parameter changes: 0–10 s.

### 8.2 Scene protocol

```swift
protocol VisualScene: AnyObject {
  static var descriptor: SceneDescriptor { get }   // id, name, category, params[], modes[]
  init(device: MTLDevice, library: MTLLibrary) throws
  func resize(to: CGSize, scale: Float)
  func update(context: FrameContext)               // signals, params, time, beat, palette, assets
  func encode(into: MTLCommandBuffer, target: MTLTexture)
}
```
Each scene declares 3–8 named sliders (mapped to generic `shape/complexity/speed/density/fill/tilt/edge/contrast` IDs so presets and macros stay portable) and optional `modes`. Every scene must react structurally to kicks and stay at 60 fps at 1080p on an M1 (base) and 4K on M-series Pro/Max.

### 8.3 Built-in scene set (original designs; names are ours)

**A. Asset scenes, where our own media comes first (P0)**

1. **Canvas**: the media FX engine. Source: image, video loop, webcam, Syphon input (P2), Serato album art, or a live colour field if empty. Modes (each kick-reactive):
   `clean`, `warp` (domain-warp drag), `spiral` (Droste log-polar), `infinity` (recursive frame tunnel), `corridor` (one-point-perspective hallway papered with the image), `rooms` (fly through image-papered rooms), `planet` (sphere wrap), `wall` (grid of delayed screens), `melt` (advection), `shatter` (Voronoi fracture), `split` (RGB channel tears), `terrain` (luma heightfield flyover), `crawl` (contour flow, image stays readable), `mosh` (motion-vector datamosh), `sort` (pixel sort), `slitscan`, `poster` (posterize + ink edges), `solar` (solarize), `halftone`, `tape` (VHS damage), `kaleido`.
   Controls: Effect dry/wet, FX-chain dry/wet, swipe (split effect/plain), fit (cover ↔ contain), speed, amount, mode prev/next.
2. **Canvas Filter**: stylise the source: `ascii`, `dither`, `1-bit`, `led-wall`, `crt`, `thermal`, `night-vision`, `edge`, `duotone`, `chrome`, `holo`, `pixel`, `glass`, `voxel`, `bokeh`, `matrix rain`, `smoke`.
3. **Object**: 3D model turntable (GLB/USDZ/OBJ/STL/PLY). Looks: `solid`, `shatter`, `dust` (point cloud), `hologram`, `slices`, `voxel`. Kick = rotation punch and light re-angle; palette-lit.
4. **Deck Split**: two media sources, one per deck, blended by `mixPosition` from the crossfader (or by deck level). Lets each DJ or track have its own visual identity.
5. **Shader**: run a user GLSL/ISF fragment shader (§9.5) with audio uniforms; live code panel (P2) with hot reload.

**B. Generative scenes (P1, at least 8 for v1; more later)**

6. **Smoke**: domain-warped fBm fluid shader; bass deepens the warp, kicks bloom.
7. **Bulb**: raymarched Mandelbulb; kicks random-walk the power; tilt/orbit slider.
8. **Lattice**: raymarched Mandelbox architecture rebuilding on kicks.
9. **Kaleid**: Kali-set fractal mandala; sub breathes the zoom.
10. **Flow**: GPU stable-fluids with ~250k particles; audio injects dye and vorticity.
11. **Flock**: 64k GPU boids forming a chrome swarm; kicks scatter, builds tighten.
12. **Growth**: reaction-diffusion (Gray-Scott) seeded by onsets; can be masked by a logo.
13. **Dive**: endless fractal tunnel descent; speed follows tempo.
14. **Geometry**: rings of morphing polygons (tri → square → circle) stepping on beats; good for long stretches.
15. **Rig**: virtual stage: beams, lasers, LED-strip wall, haze; patterns change on phrase; built for clubs.
16. **Constellation**: node graph grown from kicks/mids/highs.

**C. Utility**

17. **Meters**: spectrum, waterfall, oscilloscope, goniometer, Lissajous (measures; ignores React).
18. **Solid / Strobe / Black**: utility scenes for cues.

### 8.4 Global FX chain (order fixed, each bypassable)

1. Symmetry/kaleidoscope (0 off, 1 mirror, 2 quad, 3–12 radial) with smooth fold transitions
2. Tiles (wallpaper grid count)
3. Twist (radial vortex ±)
4. Slice (horizontal shear bands)
5. Spin (rotation drift)
6. Lens material (amount + style: glass ribs, glass fan, anamorphic, melt, glitch, pixels, fly-eye)
7. Trails / feedback (persistence, zoom, rotate, hue shift in feedback)
8. Heat / bloom + kick flash + chromatic fringe
9. Colour: palette map, hue drift, saturation, contrast, invert (momentary)
10. Vignette
11. Strobe (beat-synced, rate 1/4…1/32, **subject to the flash limiter**)
12. Fade/Blackout with styles: fade, iris, scatter, ink, letterbox, dissolve, focus, pixel-resolve

### 8.5 Palettes

24 built-in 5-colour palettes plus user palettes. **Extract palette** from any image/video frame (k-means in Lab, sorted by luminance). Optional **auto-palette from now-playing album art**. Hue drift walks the palette over time. Palette changes crossfade over 0.5 s.

---

## 9. Assets ("use what we already have")

### 9.1 Library

- An **Asset Library** panel (grid with thumbnails, search, tags, favourites, folders) backed by a managed store (`Application Support/OnOneVisuals/Media/`) with content-hash IDs. Import by drag-drop from Finder or "Watch folder" (auto-import a folder such as `~/OneDrive/On One/Visual Assets`).
- Asset types: **image** (JPEG, PNG, HEIC, TIFF, WebP, GIF animated, SVG rasterised, PSD flattened), **video** (MP4/MOV H.264/HEVC incl. alpha, ProRes incl. 4444, HAP family), **image sequence** folder, **3D model** (GLB/glTF single-file, USDZ, OBJ, STL, PLY), **font** (TTF/OTF), **shader** (ISF `.fs`+JSON, GLSL fragment), **LUT** (.cube) (P2).
- On import: generate a thumbnail, extract the palette, detect alpha (logo vs photo), read duration/fps, pre-convert unsupported codecs (offer to transcode to HAP or ProRes via AVAssetExportSession/ffmpeg if present).
- A drop target does what Photism does: an opaque image goes to **Canvas source + palette**, a transparent image goes to an **Emblem**, with a toast offering "use as the other instead".

### 9.2 Video playback

- Loop modes: loop, ping-pong, play-once-hold. Speed: free (0.25–4×) or **beat-synced** (stretch the loop to N bars at the current BPM). Kick-retrigger option (jump to a cue on kick/drop).
- Preload/decode ahead; no hitch on switch (the next clip is pre-rolled when a preset that uses it is queued).
- Up to 4 concurrent 1080p clips at 60 fps on M1.

### 9.3 Emblems (logos)

- Up to 4 image emblems + 1 3D emblem. Per emblem: position/scale/rotation via on-canvas handles (control window only), opacity, pulse (kick-reactive scale/brightness), spin, palette↔white tint, invert, shadow, blend `over / fill (logo cut-out of visual) / original`, `clean` (above FX) vs refracted (inside FX), skip-lens.
- **Logo flash** action: momentary full-screen logo on a pad (with hold or one-shot timing in beats).

### 9.4 Text

- Text layer with a list of lines (DJ name, event, "ON ONE", hashtag, socials). Next/prev line via key or MIDI. Fonts: bundled set of open-licensed display fonts (OFL) + user fonts. Looks: none, rise, spell (letter per kick), stack, sweep, ring. Transitions: cut, fade, spring. Optional **auto now-playing text** ("Artist – Title" from Serato) with a configurable template and display duration on track change (default off).

### 9.5 Shaders (ISF)

- Import ISF (Interactive Shader Format) fragment shaders, which are widely available and used in VDMX/Resolume. Translate GLSL → MSL at import (via SPIRV-Cross or glslang+spirv-cross built as a tool). ISF `INPUTS` become app params (and are therefore modulatable).
- Provide audio uniforms: `audioLevel`, `bass`, `mid`, `high`, `kick`, `snare`, `hat`, `beatPhase`, `barPhase`, `bpm`, `build`, `palette[5]`, `spectrum` (texture), `prevFrame` (texture), `inputImage` (current Canvas source).
- Shader compile errors show inline; a failed shader never takes down the render (fallback to the previous scene).

### 9.6 Packs

`.oovpack` = zip of `manifest.json` + assets + presets + optional ISF scenes. Import/export from the library. Used to move a whole show between Macs.

---

## 10. Composition: layers and deck-aware A/B

- **Two scene slots: A and B.** Each slot holds a full *Look* (scene + its params + mod settings). The **mix** between A and B is controlled by one of:
  - `manual` (on-screen T-bar / MIDI fader),
  - `crossfader` (follows the DJ's crossfader, with a curve setting and an optional "invert"),
  - `liveDeck` (cut or fade to the look of the live deck when Serato's live deck changes),
  - `off` (A only).
- Blend modes for A over B: `mix`, `screen`, `add`, `multiply`, `over (alpha)`, `under`, `mask (A's luma masks B)`, `luma key`, `difference`.
- **Overlay layers** above the mix: emblems, text, a "Canvas overlay" (e.g. a transparent video loop with alpha on top of everything).
- **Cue/Preview:** the control window shows **Program** (what the room sees) and **Preview** (the next look you're editing). "Take" (key `Enter` / pad) sends Preview → Program with the chosen transition. This is a core live-VJ workflow, and it means the operator never edits live by accident.

---

## 11. Looks, presets and automation for DJs

### 11.1 Presets

- A preset stores a complete Look (scene, mode, all params, mod slots, palette, FX chain, layer, overlays optional, asset references by ID). Thumbnails are captured on save. Folders, favourites, search, tags.
- Factory presets are read-only; "Update" and "Revert" for user presets; dirty indicator.
- **Banks:** 8 banks × 16 pads = 128 slots, mapped 1:1 to MIDI pads/program changes; a grid UI resembling a pad controller.
- **Morph time** global setting (0 ms = cut, up to 10 s). **A/B swap** (`B`), **undo** last 20 look changes (`U`).
- Randomizers: **Shuffle** (new scene + palette, `X`), **Roll scene** (new mode + scene sliders, `N`), **Roll look** (new macros + palette, `L`). They respect "locks" (lock icon on any param or on the asset, so a shuffle keeps our logo/photo).

### 11.2 Auto-pilot (auto-cycle)

- Modes: off, **every N bars** (4/8/16/32/64, phrase-aligned using Link bar count, or the kick-locked internal tracker), timer (5 s–30 min), **on track change**, **on drop**.
- Pool: presets in the current folder/bank/favourites/tagged, or "shuffle scenes".
- Never repeats until the pool is exhausted; respects locked assets; changes land on the downbeat.
- **Energy-aware**: each preset gets an energy rating (1–5, set by the user or estimated from its params). Auto-pilot picks presets whose energy matches the current `build`/energy level (breakdown → calm looks, drop → high-energy looks).

### 11.3 Show events (pads/keys)

Momentary or latched actions, each MIDI-learnable: **Blackout** (with fade style), **Strobe** (beat-synced, limited), **Flash white**, **Logo flash**, **Invert**, **Freeze frame**, **Kick boost** (temporarily max React), **Drop!** (fires the "drop" event manually: transition to the drop look plus an FX burst), **Next look**, **Prev look**, **Take preview**, **Tap tempo**, **Downbeat reset**, **Panic** (clears all momentaries, resets FX to the preset, fades from black in 1 s).

### 11.4 Track → Look rules (DJ-specific, P1)

A rules table evaluated when a track becomes live (from §5.4):

| Condition (any field from Serato metadata) | Action |
|---|---|
| `comment contains "#vis:sunset"` | Load preset tagged `sunset` |
| `genre = "Techno"` | Set auto-pilot pool = folder "Techno" |
| `bpm in 160…180` | Pool = "DnB" |
| `artist = "X"` | Set Canvas source = asset "X_artwork.mp4" |
| `crate/playlist = …` (if parsable) | … |

Plus "tag the current track with the current look" (one button), which writes a rule `title+artist → preset`. Rules are stored in a JSON file and editable in a table UI. Without metadata, rules simply never fire.

---

## 12. Control window (UI)

**Layout (single window, dark theme, 1440×900 minimum, also usable at 1280×800):**

```
┌───────────────┬──────────────────────────────┬───────────────────┐
│ ASSETS        │  PREVIEW        │  PROGRAM    │ INSPECTOR         │
│ library grid  │  (editable)     │  (live)     │ tabs: Tune | FX | │
│ drag to slots │                 │             │ Scene | Media |   │
│               ├─────────────────┴─────────────┤ Mod | Output      │
│ SCENES        │ MACROS: React Chaos Trails Heat Bright Decay      │
│ PRESETS/BANKS │ PAD GRID 4×4 (bank 1–8)      │ SHOW EVENTS       │
├───────────────┴──────────────────────────────┴───────────────────┤
│ STATUS: Serato ✓ │ Link ✓ 128.0 BPM ●●●○ bar 3/8 │ Deck A ▶ "Artist – Title" │ in −12 dB │ 60 fps │ GPU 41% │
└──────────────────────────────────────────────────────────────────┘
```

- Everything is reachable by keyboard; every control is MIDI-learnable (right-click → Learn).
- The status bar is always visible: audio source, Serato detection, Link peers/BPM/beat dots/bar-in-phrase, now-playing per deck, live deck, input level, fps, GPU load, dropped-frame counter, flash-limiter active indicator.
- **Performance mode** (`Cmd+P`): hides the inspector, enlarges the pads/macros/show events for touch-screen or trackpad use.
- A debug overlay (`D`) in the control window shows bands, onsets, beat grid alignment and latency.

### 12.1 Keyboard map (control window)

| Key | Action |
|---|---|
| 1–9, 0 | Pads 1–10 of current bank (load to Preview, or direct to Program if "live edit" on) |
| ← / → | Previous/next scene |
| Tab | Scene browser |
| Q | Preset browser |
| P | Palette card |
| G | Toggle inspector |
| Enter | Take Preview → Program |
| X / N / L | Shuffle / roll scene / roll look |
| B / U | A/B swap / undo look |
| T | Tap tempo · `Shift+T` downbeat reset |
| Space (hold) | Strobe (momentary) |
| K | Blackout toggle |
| F | Flash white (momentary) |
| O | Open/close output window(s) |
| C | Camera on/next camera |
| ] / [ | Next/prev text line |
| R | Record program on/off |
| S | Save still |
| D | Debug overlay |
| Esc | Close browser/card; **double-Esc = Panic** |

The output window answers only to `Esc` (exit fullscreen) and `F`/double-click (fullscreen). It never shows UI or a cursor.

---

## 13. MIDI and controllers

- **MIDI learn** for any param (CC absolute/relative, 14-bit NRPN, pitch bend), any action (note, CC>64, program change), pads → preset slots. Learned bindings show chips. Takeover modes for knobs: jump / pickup / scale.
- **Program change n → slot n** on a configurable channel (no setup).
- **Mapping files** per controller (save/load), separate from the Serato controller *profiles* (§5.3). Both can be the same physical device.
- **Ship mapping templates** for common VJ pad controllers: Akai APC Mini mk2, Novation Launchpad Mini/X, Akai MIDImix, Korg nanoKONTROL2, with LED feedback (pad colour = preset colour, blinking = queued).
- **Game controllers** (Xbox/PS/Switch): sticks → params, buttons → actions.
- **Avoid conflicts with Serato:** by default we *listen* to the DJ controller and never send to it. Sending to it is opt-in.

---

## 14. Outputs

- **Output windows:** one per display (`O` opens on the next external display, borderless fullscreen). Per output: resolution (window / 1280×720 / 1920×1080 / 2560×1440 / 3840×2160 / 1080×1920 / custom), aspect handling (fill/fit/stretch), **edge-blend/keystone (P3)**, test pattern, identify.
- **Output assignment:** each output shows `Program` (default), `Preview`, `Scene A only`, `Scene B only`, or `Clean (no overlays)`. Example: LED wall gets Program with logos, while the stream gets Clean.
- **Syphon server** per output (`On One Visuals – Main`, etc.). NDI sender (P3).
- **Remember output layout per display set**: reopen automatically on launch with the last look (for fixed installs and quick club setups).
- Control window **Program monitor mirrors the output's frames** (no double rendering) when outputs are open.
- **Display sleep prevention** while outputs are active (`IOPMAssertion`).
- **Recorder (P2):** records Program (or a chosen output) + captured audio to HEVC or ProRes 422 `.mov`, streamed to disk (unlimited length), crash-safe (fragmented MOV), with a chosen aspect (16:9/9:16/1:1 crop). Output folder setting.

---

## 15. Safety: photosensitivity and venue reliability

- **Flash limiter (on by default, cannot be removed, can be loosened):** measures frame-to-frame luminance change on a downsampled frame (and saturated-red flashes) and limits the rate of large transitions to **≤ 3 flashes per second**, in line with WCAG 2.3.1 / Harding guidance, by clamping exposure delta and strobe rate. Indicator lights when active. Setting: `Strict` (default) / `Standard` / `Off (I accept responsibility)` with a confirmation dialog, and a reminder each launch while off.
- Onboarding shows a one-time photosensitivity notice with venue guidance (sign at the door).
- **Panic** (double-Esc / MIDI) always works, even while a shader is compiling.
- **Never crash the output:** scene/shader/asset errors fall back to the last good frame and then to a safe scene, logged to a "Problems" panel. Watchdog: if the render thread stalls > 500 ms, the output shows the last good frame and the renderer restarts.
- **Thermal/perf governor:** if fps drops below target for 2 s, step down the internal render scale, then particle counts, before frames drop. Visible in the status bar.
- **No network needed** at runtime. No telemetry. The only exception is the opt-in preset remote, which listens on the local network so a phone or iPad can load saved presets (see DECISIONS.md).
- Autosave of the working state every 30 s; restore on relaunch after a crash ("restore last show?").

---

## 16. Persistence and file formats

```
~/Library/Application Support/OnOneVisuals/
  Library.json            # assets index (id, hash, type, tags, palette, thumbs path)
  Media/<hash>.<ext>      # managed asset copies (or references, user choice)
  Thumbs/
  Presets/<folder>/<name>.oovpreset   # JSON
  Banks.json              # 8×16 slot assignments
  Rules.json              # track → look rules
  MIDI/<mapping>.json
  Controllers/<profile>.json          # Serato controller profiles
  Settings.json           # audio source, AV offset, outputs layout, limiter, etc.
  Logs/
```
All JSON is versioned (`"schema": 1`) with migrations. A **Show file** (`.oovshow`) = a zip of presets + banks + rules + mappings + referenced media, for moving between Macs.

---

## 17. Non-functional requirements

| Requirement | Target |
|---|---|
| Frame rate | 60 fps at 1080p output on M1 8 GB with any built-in scene + 1 layer + full FX; 60 fps at 4K on M1 Pro and up; 120 Hz control window where supported |
| Audio→visual latency | ≤ 40 ms (excluding display), adjustable AV offset |
| Beat accuracy | With Link: beat events within ±5 ms of Link beat time; without Link: BPM within ±0.5 on steady 4/4 after 8 bars |
| Startup | < 3 s to a running output with the last look |
| Stability | 6-hour soak test with the simulator: no crash, memory growth < 50 MB, no frame stalls > 100 ms |
| Scene switch | No dropped frames when switching presets with preloaded media |
| CPU | Analysis < 5% of one P-core |
| Permissions | Graceful flows for System Audio Recording, Camera, Screen capture (Syphon not needed for Syphon itself) |

---

## 18. Testing strategy

- **Unit tests** (`swift test`) for: analysis features with fixture audio, beat tracker, Link wrapper (with a local peer), modulation math, preset (de)serialisation and migration, Serato `.session` parser (fixtures), controller profile mapping, rules engine, palette extraction, ISF parser.
- **Render tests:** offscreen render of each scene for N frames with a deterministic seed and fixed signals; assert no NaNs or all-black frames, frame time under budget on CI hardware; golden-image comparisons with tolerance for FX chain stages.
- **Integration:** `OOSim` scenario scripts (e.g. "two tracks, crossfade at bar 33, drop at bar 49") drive the full app headless; assertions on events (`trackChanged`, `drop`, auto-pilot changes on bar 33/49).
- **Soak:** 6-hour simulator run with auto-pilot every 8 bars, recorded metrics.
- **Manual venue checklist** (for the human, on the Serato machine): Serato detection, Link lock, controller learn, two-display output, Syphon to Resolume/OBS, flash limiter visible.

---

## 19. Delivery plan and parallel workstreams (for Codex agents)

### 19.1 Phase 0: Foundation (ONE agent, must finish first, ~1 run)

- Repo layout, XcodeGen `project.yml`, local Swift packages for each module (§4.1) with stub public APIs, `OOCore` types, `SignalBus`, param system, app shell that opens a control window + an output window, Metal clear-colour render loop at 60 fps, CI script `scripts/ci.sh` (`xcodegen && xcodebuild build test` + `swift test` per package), `.gitignore`, `docs/ARCHITECTURE.md` with the interfaces frozen.
- **Acceptance:** `scripts/ci.sh` passes; the app launches; the output window opens fullscreen on a second display; interfaces in `OOCore` are documented, because all later workstreams code against them.

### 19.2 Phase 1: parallel workstreams (one Codex agent each, separate git worktrees/branches)

| WS | Agent | Owns (paths) | Deliverables | Depends on |
|---|---|---|---|---|
| **W1 Audio & Tempo** | codex-audio | `Packages/OOAudio`, `Packages/OOTempo` | Process tap on a named app + input devices, ring buffer, analysis (§6), Link integration (C++ bridge), internal beat tracker, tap tempo, phrase counter; tests with fixtures | Phase 0 |
| **W2 Serato bridge & Sim** | codex-serato | `Packages/OOSerato`, `Packages/OOSim` | Process detection, session-file parser + tailer with fixtures, GEOB tag reader, controller profiles + learn wizard model, deck-state/liveDeck model, simulator (audio player, Link peer, virtual MIDI, fake sessions) | Phase 0 |
| **W3 Render core & FX** | codex-render | `Packages/OORender/Core`, `/FX` | Frame graph, scene protocol, A/B compositor + blend modes, global FX chain (§8.4), palettes, auto-exposure, feedback, transitions, flash limiter, perf governor, offscreen test harness | Phase 0 |
| **W4 Scenes** | codex-scenes (can be split into 2 agents: asset scenes / generative scenes) | `Packages/OORender/Scenes` | Canvas (all modes), Canvas Filter, Object, Deck Split, Shader host, ≥ 8 generative scenes, Meters, utility scenes | W3 scene protocol (frozen in Phase 0) |
| **W5 Assets & Media** | codex-assets | `Packages/OOAssets` | Library store, import pipeline, thumbnails, palette extraction, video playback → Metal textures (AVFoundation + HAP), beat-synced looping, 3D loaders, fonts, ISF parser + GLSL→MSL translation, packs | Phase 0 |
| **W6 Control, MIDI, Mod, Presets** | codex-control | `Packages/OOControl`, `Packages/OOMod` | Action system + undo, keyboard map, MIDI learn, mappings, game controller, modulation matrix, LFOs/envelopes, presets/banks/morph, randomizers, auto-pilot, rules engine | Phase 0 |
| **W7 App UI & Outputs** | codex-ui | `App/`, `Packages/OOOutput` | SwiftUI control window (§12), browsers, inspector, mod popover, pad grid, status bar, onboarding (permissions, Serato Link setup, photosensitivity), output windows, Syphon, recorder, settings, persistence glue | Phase 0; integrates the others' public APIs |

**Rules for parallel agents:**
- Each agent works **only inside its owned paths** on its own branch (`ws/w1-audio` …). Changes to `OOCore` interfaces go through a short `docs/INTERFACE_CHANGES.md` note and must stay backward compatible.
- Each agent keeps `docs/progress/<WS>.md` updated (done, next, blockers) and commits in small, green steps (`scripts/ci.sh` must pass before every commit).
- No agent pushes or merges to `main`. The coordinator reviews and merges.

### 19.3 Phase 2: Integration (ONE agent + coordinator)

Merge W1–W7, wire end to end, run the `OOSim` scenarios, soak test, performance pass, fix-up. **Acceptance:** the full acceptance list in §20 passes on the dev Mac using the simulator.

### 19.4 Phase 3: polish and stretch

NDI, edge-blend/keystone, per-deck audio spike (§5.5), Serato MIDI-output spike, live shader code panel, LUTs, FBX, more scenes, more controller profiles.

---

## 20. v1 acceptance criteria (end-to-end)

1. With the simulator playing two tracks into the "Serato" process tap path and a Link peer at 124 BPM, the status bar shows `Serato ✓ · LINK 124.0`, beat dots stay in time, and bar/phrase counters are correct.
2. Dropping a JPEG makes it the Canvas source and changes the palette; dropping a transparent PNG adds an emblem; both survive preset changes when locked.
3. Dropping an MP4 and a HAP `.mov` plays both looped, beat-synced to 4 bars at the Link tempo.
4. Every built-in scene renders at ≥ 60 fps at 1080p on the dev Mac (status bar shows fps), reacts visibly to kicks, and never outputs NaN or black frames (render tests).
5. Auto-pilot every 8 bars changes the look exactly on bars 9, 17, 25… (simulator assertions).
6. The simulator's crossfader sweep moves the A/B mix when the mix source is `crossfader`; `liveDeck` switches looks after a transition completes.
7. A synthetic Serato session where track "X" with comment `#vis:sunset` goes live loads the `sunset`-tagged preset.
8. MIDI learn on a virtual MIDI CC drives React; program change 3 loads slot 3.
9. The output window on a second display shows no UI or cursor; Syphon is visible in a Syphon client (Simple Client) at the fixed size.
10. Strobe at 1/16 at 128 BPM is limited to ≤ 3 flashes/s with the limiter on (measured by the render test).
11. Panic recovers to the preset look from any state within 1 s.
12. A 6-hour soak passes the §17 stability targets.

---

## 21. Out of scope for v1 (explicitly cut producer features)

DAW plugins (VST3/AU/Max for Live), DAW parameter automation and arrangement lanes, the in-app track player/waveform/scrubbing, offline render/export of songs, DAW-transport-synced recording, the per-DAW-track sidechain plugin, lyric timing to a track, video-as-track, browser/web build, Windows/Spout, social-media render presets beyond a simple recorder aspect option.

---

## 22. Risks and open questions

| Risk / question | Mitigation |
|---|---|
| Serato history format changes between versions | Defensive parser, fixtures per version, feature degrades to "no metadata" |
| Process tap permission prompts / TCC quirks | Clear onboarding; fallback to interface input or loopback |
| Link GPL licence | OK for private use; get a commercial licence or swap to the internal tracker before any public release |
| Per-deck audio may be impossible with some hardware | Optional layer; controller faders give deck state anyway |
| GLSL→MSL translation for ISF | Use SPIRV-Cross; keep a curated set of tested shaders |
| HAP decoding | Use an existing open-source HAP decoder (BSD) via a texture upload path; test with Resolume-exported HAP files |
| No Serato on the dev Mac | `OOSim` is a first-class deliverable; final check on the DJ laptop (§18 checklist) |
| **Open (for us):** which DJ controllers do we play on? | Prioritise their profiles |
| **Open (for us):** one projector or several outputs? Resolume in the chain? | Affects Phase 1 priority of multi-output vs Syphon |
| **Open (for us):** where do our assets live (folder path)? | Watch-folder default |
