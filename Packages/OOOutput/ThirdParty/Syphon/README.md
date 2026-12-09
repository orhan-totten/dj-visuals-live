# Syphon server transport

The Objective-C transport files and licence come from [Syphon Framework](https://github.com/Syphon/Syphon-Framework/tree/f4761677a45b8034a3c2069ec0f3d2553da81fba) at commit `f4761677a45b8034a3c2069ec0f3d2553da81fba`. The source subset contains the shared server and its IPC dependencies. Each Objective-C translation unit imports the upstream prefix header for standalone SwiftPM builds. OOOutputMetalServer copies completed BGRA frames into the upstream server's IOSurface.
