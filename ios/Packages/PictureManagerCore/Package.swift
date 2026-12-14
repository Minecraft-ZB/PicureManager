// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PictureManagerCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "PictureManagerCore",
            type: .static,
            targets: ["PictureManagerCore"]
        ),
    ],
    targets: [
        .target(
            name: "PictureManagerCore",
            path: "Sources/PictureManagerCore"
        ),
        .testTarget(
            name: "PictureManagerCoreTests",
            dependencies: ["PictureManagerCore"],
            path: "Tests/PictureManagerCoreTests"
        ),
    ]
)
