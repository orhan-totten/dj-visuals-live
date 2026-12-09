// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOTempo",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOTempo", targets: ["OOTempo"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOTempo", dependencies: ["OOCore"]),
        .testTarget(name: "OOTempoTests", dependencies: ["OOTempo"]),
    ]
)
