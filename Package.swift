// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HydrateMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HydrateCore", targets: ["HydrateCore"])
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
        .testTarget(
            name: "HydrateCoreTests",
            dependencies: ["HydrateCore"],
            path: "tests/HydrateCoreTests"
        )
    ]
)
