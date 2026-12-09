// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOControl",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOControl", targets: ["OOControl"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOControl", dependencies: ["OOCore"]),
        .testTarget(name: "OOControlTests", dependencies: ["OOControl"]),
    ]
)
