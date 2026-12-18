// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AudioStudioUI",
    defaultLocalization: "vi",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "StudioDesignSystem", targets: ["StudioDesignSystem"]),
        .library(name: "StudioFixtures", targets: ["StudioFixtures"]),
        .library(name: "StudioScreens", targets: ["StudioScreens"]),
        .library(name: "StudioBackend", targets: ["StudioBackend"]),
        .executable(name: "AudioStudioApp", targets: ["AudioStudioApp"]),
        .executable(name: "SVGRenderer", targets: ["SVGRenderer"])
    ],
    targets: [
        .target(
            name: "StudioDesignSystem",
            path: "Sources/StudioDesignSystem"
        ),
        .target(
            name: "StudioFixtures",
            dependencies: ["StudioDesignSystem"],
            path: "Sources/StudioFixtures"
        ),
        .target(
            name: "StudioScreens",
            dependencies: ["StudioDesignSystem", "StudioFixtures"],
            path: "Sources/StudioScreens"
        ),
        .target(
            name: "StudioBackend",
            dependencies: ["StudioDesignSystem", "StudioFixtures"],
            path: "Sources/StudioBackend",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate")
            ]
        ),
        .executableTarget(
            name: "AudioStudioApp",
            dependencies: ["StudioDesignSystem", "StudioFixtures", "StudioScreens", "StudioBackend"],
            path: "Sources/AudioStudioApp",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "SVGRenderer",
            path: "Tools/SVGRenderer",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit")
            ]
        ),
        .testTarget(
            name: "AudioStudioAppTests",
            dependencies: ["AudioStudioApp", "StudioBackend", "StudioFixtures"],
            path: "Tests/AudioStudioAppTests"
        ),
        .testTarget(
            name: "StudioUITests",
            dependencies: ["StudioDesignSystem", "StudioFixtures", "StudioScreens"],
            path: "Tests/StudioUITests"
        ),
        .testTarget(
            name: "StudioSnapshotTests",
            dependencies: ["StudioDesignSystem", "StudioFixtures", "StudioScreens"],
            path: "Tests/StudioSnapshotTests"
        ),
        .testTarget(
            name: "StudioBackendTests",
            dependencies: ["StudioBackend", "StudioFixtures", "StudioDesignSystem", "StudioScreens"],
            path: "Tests/StudioBackendTests"
        )
    ]
)
