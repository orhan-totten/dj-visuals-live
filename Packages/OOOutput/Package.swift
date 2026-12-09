// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OOOutput",
    platforms: [.macOS("14.2")],
    products: [.library(name: "OOOutput", targets: ["OOOutput"])],
    dependencies: [.package(path: "../OOCore")],
    targets: [
        .target(name: "OOOutput", dependencies: ["OOCore", "CSyphon"],
                resources: [.copy("SyphonLicense.txt")]),
        .target(name: "CSyphon", path: "ThirdParty/Syphon", exclude: ["README.md", "License.txt"],
                cSettings: [.unsafeFlags(["-fobjc-arc"])],
                linkerSettings: [.linkedFramework("IOSurface"), .linkedFramework("AppKit"), .linkedFramework("Metal")]),
        .testTarget(name: "OOOutputTests", dependencies: ["OOOutput"]),
    ]
)
