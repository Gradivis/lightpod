// swift-tools-version:6.2
import Foundation
import PackageDescription

// ASR and VAD only (traits: []): drops TTS and diarisation. Keep `traits: []`: FluidAudio's default traits compile in
// GPL-licensed eSpeak data, which an MIT app cannot ship. SwiftPM still fetches FluidAudio's 94 MB NemoTextProcessing
// binary; if that download hangs, LIGHTPOD_FLUIDAUDIO can point at a local checkout whose binaryTarget uses a path
// instead (see README, "Build and run").
let fluidAudio: Package.Dependency = ProcessInfo.processInfo.environment["LIGHTPOD_FLUIDAUDIO"].map {
    .package(path: $0, traits: [])
} ?? .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.6", traits: [])

let package = Package(
    name: "LightPod",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "LightPod", targets: ["LightPod"]),
        .executable(name: "lpbench", targets: ["lpbench"]),
    ],
    dependencies: [
        fluidAudio,
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.18.0"),
    ],
    targets: [
        .target(
            name: "LightPodCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        .executableTarget(name: "LightPod", dependencies: ["LightPodCore"]),
        .executableTarget(name: "lpbench", dependencies: ["LightPodCore"]),
        .testTarget(name: "LightPodCoreTests", dependencies: ["LightPodCore"]),
    ],
    swiftLanguageModes: [.v5]
)
