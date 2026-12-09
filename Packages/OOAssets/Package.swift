// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOAssets",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOAssets", targets: ["OOAssets"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOAssets", dependencies: ["OOCore", "OOHap"]),
        .target(name: "OOHap", path: "ThirdParty/Hap",
                exclude: ["LICENSE.Hap", "README.md", "Snappy/COPYING", "BCDec/LICENSE"],
                cSettings: [.headerSearchPath("Snappy")],
                cxxSettings: [.define("SNAPPY_HAVE_NEON", to: "1", .when(platforms: [.macOS]))]),
        .testTarget(name: "OOAssetsTests", dependencies: ["OOAssets"], resources: [.copy("Fixtures")]),
    ],
    cxxLanguageStandard: .cxx17
)
