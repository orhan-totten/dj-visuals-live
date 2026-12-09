# Ableton Link

- Ableton Link [3.1.5](https://github.com/Ableton/link/releases/tag/Link-3.1.5), commit `45931b8bd2a7066f1950f2a0beab81a0c51f28fe`. The vendored SDK headers and [licence](Bridge/Vendor/Link/LICENSE.md) are in `Bridge/Vendor/Link`.
- Asio 1.36.0, commit `231cb29bab30f82712fcd54faaea42424cc6e710`, is the standalone Asio revision pinned by Link. Its headers and [licence](Bridge/Vendor/Asio/LICENSE_1_0.txt) are in `Bridge/Vendor/Asio`.
- The Link interface scanner is built with `ONONE_LINK_LOOPBACK_ONLY`. This limits discovery to macOS loopback, where Serato and the simulator can run on the same Mac without a network connection.
- Link is GPLv2 or later. Obtain a commercial licence or resolve the GPL distribution requirements before distributing an app containing this bridge.
