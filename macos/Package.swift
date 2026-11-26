// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DexBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DexBarCore", targets: ["DexBarCore"]),
        .executable(name: "DexBar", targets: ["DexBar"])
    ],
    targets: [
        .target(
            name: "DexBarCore",
            path: "Sources/DexBarCore"
        ),
        .executableTarget(
            name: "DexBar",
            dependencies: ["DexBarCore"],
            path: "Sources/DexBar"
        ),
        .testTarget(
            name: "DexBarTests",
            dependencies: ["DexBarCore"],
            path: "Tests/DexBarTests"
        )
    ]
)
