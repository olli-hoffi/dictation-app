// swift-tools-version:6.0
// Dictation OS -- local Wispr Flow replacement for macOS. Design of record: PRD.md.
//
// Dependency policy for the build order: this manifest starts dependency-free so the first
// `swift build` only proves the toolchain + macOS 26 SDK (M0 exit criterion 1). The ASR engine
// dependencies (WhisperKit, FluidAudio) are added in the M0 bake-off step, once hello-world builds.
import PackageDescription

let package = Package(
    name: "dictation-os",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "DictationCore", targets: ["DictationCore"]),
        .executable(name: "DictationApp", targets: ["DictationApp"]),
        .executable(name: "asr-bakeoff", targets: ["asr-bakeoff"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.0.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.4"),
    ],
    targets: [
        .target(
            name: "DictationCore"
        ),
        .executableTarget(
            name: "DictationApp",
            dependencies: [
                "DictationCore",
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            // AppKit + CGEventTap C callbacks are painful under Swift 6 strict concurrency.
            // The app target uses the Swift 5 language mode; DictationCore stays on Swift 6.
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "asr-bakeoff",
            dependencies: [
                "DictationCore",
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "DictationCoreTests",
            dependencies: ["DictationCore"]
        ),
    ]
)
