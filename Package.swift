// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HydrateMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HydrateCore", targets: ["HydrateCore"]),
        .library(name: "HydrateVision", targets: ["HydrateVision"])
    ],
    targets: [
        .target(
            name: "HydrateCore",
            path: "src/HydrateCore",
            resources: [
                .copy("Shaders/WaterShaders.metal")
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .target(
            name: "HydrateVision",
            path: "src/HydrateVision",
            linkerSettings: [
                .linkedFramework("CoreML"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .testTarget(
            name: "HydrateCoreTests",
            dependencies: ["HydrateCore"],
            path: "tests/HydrateCoreTests"
        ),
        .testTarget(
            name: "HydrateVisionTests",
            dependencies: ["HydrateVision"],
            path: "tests/HydrateVisionTests"
        )
    ]
)
