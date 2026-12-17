// swift-tools-version: 6.0
import PackageDescription

// Phase 0: a core library plus throwaway spike executables that test the
// architecture's main bets. The app target arrives in Phase 1.
let infoPlist: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                  "-Xlinker", "Support/Spike-Info.plist"])
]

let package = Package(
    name: "ClipForge",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "ClipForgeCore"),
        .executableTarget(name: "ClipForge", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "spike-render", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "spike-overlay", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "spike-speech", dependencies: ["ClipForgeCore"], linkerSettings: infoPlist),
        .executableTarget(name: "spike-llm", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "spike-tts", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "spike-page", dependencies: ["ClipForgeCore"]),
        .executableTarget(name: "clipforge-cli", dependencies: ["ClipForgeCore"], linkerSettings: infoPlist),
        .testTarget(name: "ClipForgeCoreTests", dependencies: ["ClipForgeCore"]),
    ]
)
