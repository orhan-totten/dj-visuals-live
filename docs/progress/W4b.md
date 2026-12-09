# W4b — Generative and utility scenes

## Done

- Implemented the W4b catalog, kick envelopes, Meters and cue scenes. Repository CI and headless cue timing tests passed.

- Implemented Smoke, Bulb, Lattice, Kaleid, Dive, Geometry, Rig and Constellation. Heavy fractals and Smoke have scene-local resolution ceilings.

## In progress

- Implement the Flow, Flock and Growth GPU simulations and expand the offscreen tests.

## Next

- Run repository CI before each commit. Exercise the standalone GPU suite on any available Metal device.

## Blockers

- The sandbox currently reports no Metal device. The base M1 target and on-screen output need hardware verification.
- Git cannot create the linked worktree’s index or HEAD locks from this sandbox. Preserve CI-checked steps as local commit objects while retaining the changes in the worktree.
