// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOAbletonLink",
    platforms: [.macOS("14.2")],
    products: [.library(name: "COOLink", targets: ["COOLink"])],
    targets: [
        .target(
            name: "COOLink",
            path: "Bridge",
            exclude: ["Vendor/Link/LICENSE.md", "Vendor/Link/GNU-GPL-v2.0.md", "Vendor/Asio/LICENSE_1_0.txt"],
            sources: ["LinkBridge.cpp"],
            publicHeadersPath: "Headers",
            cxxSettings: [
                .headerSearchPath("Vendor/Link/include"),
                .headerSearchPath("Vendor/Asio/include"),
                .define("LINK_PLATFORM_UNIX", to: "1"),
                .define("LINK_PLATFORM_MACOSX", to: "1"),
                .define("ONONE_LINK_LOOPBACK_ONLY", to: "1")
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
