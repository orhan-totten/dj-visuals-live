// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOCore",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOCore", targets: ["OOCore"])],
    targets: [
        .target(name: "COOSignals"),
        .target(name: "OOCore", dependencies: ["COOSignals"]),
        .testTarget(name: "OOCoreTests", dependencies: ["OOCore"]),
    ],
    cLanguageStandard: .c11
)
