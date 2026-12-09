// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOControl",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOControl", targets: ["OOControl"])],
    dependencies: [.package(path: "../OOCore"), .package(path: "../OOMod"), .package(path: "../OOSerato")],
    targets: [
        .target(name: "OOControl", dependencies: ["OOCore", "OOMod", "OOSerato"]),
        .testTarget(name: "OOControlTests", dependencies: ["OOControl", "OOCore", "OOMod", "OOSerato"]),
    ]
)
