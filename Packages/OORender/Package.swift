// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OORender",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OORender", targets: ["OORender"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OORender", dependencies: ["OOCore"]),
        .testTarget(name: "OORenderTests", dependencies: ["OORender"]),
    ]
)
