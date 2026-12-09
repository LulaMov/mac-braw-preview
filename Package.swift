// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacBRAWPreview",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "MacBRAWCore",
            targets: ["MacBRAWCore"]
        ),
    ],
    targets: [
        .target(
            name: "MacBRAWCore",
            path: "shared"
        ),
        .testTarget(
            name: "MacBRAWCoreTests",
            dependencies: ["MacBRAWCore"],
            path: "tests"
        ),
    ]
)
