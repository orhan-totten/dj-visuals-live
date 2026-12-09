// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOOutput",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOOutput", targets: ["OOOutput"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOOutput", dependencies: ["OOCore"]),
        .testTarget(name: "OOOutputTests", dependencies: ["OOOutput"]),
    ]
)
