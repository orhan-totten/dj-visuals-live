// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOMod",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOMod", targets: ["OOMod"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOMod", dependencies: ["OOCore"]),
        .testTarget(name: "OOModTests", dependencies: ["OOMod"]),
    ]
)
