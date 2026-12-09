// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOSim",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "OOSim", targets: ["OOSim"]),
        .executable(name: "oosim", targets: ["OOSimTool"]),
    ],
    dependencies: [.package(path: "../OOCore"), .package(path: "../OOSerato")],
    targets: [
        .target(name: "OOSim", dependencies: ["OOCore"]),
        .executableTarget(name: "OOSimTool", dependencies: ["OOSim", "OOSerato", "OOCore"]),
        .testTarget(name: "OOSimTests", dependencies: ["OOSim", "OOSerato", "OOCore"]),
    ]
)
