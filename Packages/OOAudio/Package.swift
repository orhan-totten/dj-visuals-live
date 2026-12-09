// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOAudio",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOAudio", targets: ["OOAudio"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "COOAudio"),
        .target(name: "OOAudio", dependencies: ["COOAudio", "OOCore"]),
        .testTarget(name: "OOAudioTests", dependencies: ["OOAudio"]),
    ]
)
