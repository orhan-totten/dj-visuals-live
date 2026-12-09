# W4a — Asset scenes

## Done

- Canvas has 21 modes, source fallback, bounded temporal history, fit, swipe, effect mix and mode navigation. CanvasFXMix exposes the global-chain blend to the compositor.
- Canvas Filter has 17 styles. Deck Split supports mix position and playing-channel levels.
- Added 1080p floating-point render tests for these modes and coverage of Canvas controls, temporal history and deck endpoints.

## In progress

- Object mesh renderer and Shader host, including fallback assets and integration contracts.

## Next

- Run the full CI script after each green step. Execute the 1080p suite on Metal hardware.

## Blockers and needs manual check

- The managed runner returns no Metal device. The offscreen suite skips there by default. Set `ONONE_REQUIRE_METAL=1` on a Metal validation runner to make GPU availability mandatory.
- The host identifies as an Apple M6. Confirm the 60 fps target on an M1 and verify the integrated app on screen.
- W5 mesh and shader import contracts are pending on the Phase 0 baseline.
