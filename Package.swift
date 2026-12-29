// swift-tools-version:6.0
// OverLap Recorder: records a pilot's analog feed from a T3U Plus (through kepyur's kp_live) and cuts one clip per
// race code. See README.md. The sync code reader is the iOS app's, shared through symlinks in
// Sources/RecorderCore/Shared (Foundation + Core Image only), and so is the phone link (RecorderLink: Foundation +
// Network) and the goggles' Screen Cast client (CastCore: symlinks too); `rec-client` runs the phone's end of it on the Mac.
import PackageDescription

let package = Package(
    name: "OverLapRecorder",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RecorderEngine", targets: ["RecorderEngine", "RecorderCore"]),
        .executable(name: "overlap-rec", targets: ["overlap-rec"]),
        .executable(name: "kp-fake", targets: ["kp-fake"]),
        .executable(name: "rec-client", targets: ["rec-client"]),
    ],
    targets: [
        .target(name: "RecorderCore"),
        .target(name: "CastCore"),
        .target(name: "RecorderEngine", dependencies: ["RecorderCore", "CastCore"]),
        .executableTarget(name: "overlap-rec", dependencies: ["RecorderCore", "RecorderEngine"]),
        .executableTarget(name: "kp-fake", dependencies: ["RecorderCore"]),
        .executableTarget(name: "rec-client", dependencies: ["RecorderCore"]),
        .testTarget(name: "RecorderCoreTests", dependencies: ["RecorderCore"]),
        .testTarget(name: "RecorderEngineTests", dependencies: ["RecorderEngine", "RecorderCore", "CastCore"],
                    exclude: ["Fixtures"]),
    ],
    // the shared iOS files predate strict concurrency
    swiftLanguageModes: [.v5]
)
