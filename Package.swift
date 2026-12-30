// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "FreeClipSpatial",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "FreeClipSPP", targets: ["FreeClipSPP"]),
        .library(name: "FreeClipOTA", targets: ["FreeClipOTA"]),
        .library(name: "SpatialEngine", targets: ["SpatialEngine"]),
        .executable(name: "freeclip-cli", targets: ["FreeClipCLI"]),
        .executable(name: "FreeClipSpatial", targets: ["FreeClipApp"]),
    ],
    targets: [
        .target(
            name: "SpatialEngine",
            path: "Sources/SpatialEngine",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        .target(
            name: "FreeClipSPP",
            path: "Sources/FreeClipSPP",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
            ]
        ),
        .target(
            name: "FreeClipOTA",
            path: "Sources/FreeClipOTA"
        ),
        .executableTarget(
            name: "FreeClipCLI",
            dependencies: ["FreeClipSPP", "FreeClipOTA", "SpatialEngine"],
            path: "Sources/FreeClipCLI",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        .executableTarget(
            name: "FreeClipApp",
            dependencies: ["FreeClipSPP", "FreeClipOTA", "SpatialEngine"],
            path: "Sources/FreeClipApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "FreeClipSPPTests",
            dependencies: ["FreeClipSPP"],
            path: "Tests/FreeClipSPPTests"
        ),
    ]
)
