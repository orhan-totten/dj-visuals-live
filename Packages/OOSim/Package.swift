// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOSim",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOSim", targets: ["OOSim"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOSim", dependencies: ["OOCore"]),
        .testTarget(name: "OOSimTests", dependencies: ["OOSim"]),
    ]
)
