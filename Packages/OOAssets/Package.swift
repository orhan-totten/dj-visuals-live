// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOAssets",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOAssets", targets: ["OOAssets"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOAssets", dependencies: ["OOCore"]),
        .testTarget(name: "OOAssetsTests", dependencies: ["OOAssets"]),
    ]
)
