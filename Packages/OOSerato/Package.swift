// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOSerato",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOSerato", targets: ["OOSerato"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOSerato", dependencies: ["OOCore"], resources: [.copy("Profiles")]),
        .testTarget(name: "OOSeratoTests", dependencies: ["OOSerato", "OOCore"], resources: [.copy("Fixtures")]),
    ]
)
