// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HydrateMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HydrateCore", targets: ["HydrateCore"]),
        .library(name: "HydrateVision", targets: ["HydrateVision"]),
        .library(name: "HydrateAppCore", targets: ["HydrateAppCore"]),
        .executable(name: "HydrateApp", targets: ["HydrateApp"])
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
        .target(
            name: "HydrateAppCore",
            dependencies: ["HydrateCore", "HydrateVision"],
            path: "src/HydrateAppCore",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "HydrateApp",
            dependencies: ["HydrateCore", "HydrateVision", "HydrateAppCore"],
            path: "src/HydrateApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .executableTarget(
            name: "DrinkCamTester",
            dependencies: ["HydrateVision"],
            path: "src/DrinkCamTester",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreML"),
                .linkedFramework("Vision")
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
        ),
        .testTarget(
            name: "HydrateAppCoreTests",
            dependencies: ["HydrateAppCore", "HydrateCore", "HydrateVision"],
            path: "tests/HydrateAppCoreTests"
        )
    ]
)
