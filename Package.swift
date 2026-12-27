// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SpectrumAnalyser",
    platforms: [.macOS("14.4")],
    targets: [
        // Everything that runs on the real-time audio thread. Plain C: no allocation, no locks.
        .target(name: "CAudioEngine", path: "Sources/CAudioEngine",
                cSettings: [.unsafeFlags(["-O3"])],
                linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]),
        // Equaliser maths, presets and spectrum analysis. No UI, so it can be tested directly.
        .target(name: "SpectrumCore", dependencies: ["CAudioEngine"], path: "Sources/SpectrumCore",
                linkerSettings: [.linkedFramework("Accelerate")]),
        .executableTarget(name: "SpectrumAnalyserApp", dependencies: ["SpectrumCore", "CAudioEngine"],
                          path: "Sources/SpectrumAnalyserApp",
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Metal"),
                                           .linkedFramework("QuartzCore"), .linkedFramework("CoreAudio")]),
        .testTarget(name: "SpectrumCoreTests", dependencies: ["SpectrumCore", "CAudioEngine"],
                    path: "Tests/SpectrumCoreTests"),
    ]
)
