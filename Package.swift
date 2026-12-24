// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoxLoom",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "VoxLoom", targets: ["VoxLoom"])],
    targets: [
        .target(name: "CVoiceAI", publicHeadersPath: "include"),
        .target(name: "VoxDSP", publicHeadersPath: "include"),
        .target(name: "CAudioBridge", dependencies: ["VoxDSP"],
                path: "Sources/AudioKitCore/CAudioBridge", publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]),
        .target(name: "AudioKitCore", dependencies: ["CAudioBridge", "VoxDSP"], exclude: ["CAudioBridge"]),
        .target(name: "StudioCore", dependencies: ["VoxDSP", "CVoiceAI"]),
        .executableTarget(name: "VoxLoom", dependencies: ["StudioCore", "AudioKitCore", "VoxDSP"]),
        .testTarget(name: "VoxDSPTests", dependencies: ["VoxDSP"]),
        .testTarget(name: "AudioKitCoreTests", dependencies: ["AudioKitCore", "CAudioBridge", "VoxDSP"]),
        .testTarget(name: "StudioTests", dependencies: ["StudioCore", "VoxDSP"])
    ],
    cxxLanguageStandard: .cxx17
)
