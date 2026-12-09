# Per-deck audio spike

Core Audio can tap a Serato process's output to an individual hardware stream on macOS 14.2 and later. The device UID and stream index select an output stream. Its format sets the channel count for the tap. A device can expose both deck pairs in one four-channel stream, so the capture path would need channel selection even when a single tap succeeds. If Serato sends a stereo master stream, the individual deck signals are unavailable from that tap. [Apple process taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) · [Device stream initializer](https://developer.apple.com/documentation/coreaudio/catapdescription/init(processes:deviceuid:stream:))

A second route is a user-selected multichannel input with independently routed deck feeds. The first hardware test needs a mixer/interface and Serato configuration that expose independent signals. Play different tones on A and B, confirm the stream and channel assignment using one deck at a time, then exercise cue, faders and crossfader. Repeat after disconnecting the interface and after denying capture permission. Measure bleed and verify that both analysis timelines align with the master and beat clock.

Use a default-off feature flag if the hardware test passes. Feed each verified channel pair into its own analysis input and keep the stereo program feed for master-level and tempo analysis. Keep the capture callback limited to copying samples into preallocated buffers. Fall back to the stereo master mix when the deck route cannot be established.

The public APIs and proposed test path were inspected. Serato and a suitable mixer/interface were unavailable for a capture test.
