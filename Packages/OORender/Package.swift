// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OORender",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OORender", targets: ["OORender"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OORender", dependencies: ["OOCore"], resources: [.copy("Shaders")]),
        .testTarget(name: "OORenderTests", dependencies: ["OORender"], resources: [.copy("Goldens")]),
    ]
)
