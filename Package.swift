// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SimCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SimCore", targets: ["SimCore"]),
    ],
    targets: [
        .target(name: "SimCore"),
        .testTarget(name: "SimCoreTests", dependencies: ["SimCore"]),
    ]
)
