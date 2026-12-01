// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskTreemap",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DiskTreemap", targets: ["DiskTreemap"])
    ],
    targets: [
        .executableTarget(
            name: "DiskTreemap",
            path: "Sources/DiskTreemap"
        )
    ]
)
