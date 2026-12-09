// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOTempo",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOTempo", targets: ["OOTempo"])],
    dependencies: [
        .package(path: "../OOCore"),
        .package(path: "../OOAudio"),
        .package(path: "../../ThirdParty/link")
    ],
    targets: [
        .target(name: "OOTempo", dependencies: ["OOCore", .product(name: "COOLink", package: "link")]),
        .testTarget(name: "OOTempoTests", dependencies: ["OOTempo", "OOAudio"]),
    ]
)
