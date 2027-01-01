// swift-tools-version: 6.0
import PackageDescription

// Run scripts/build-speech-library.sh once first: it puts transcribe.cpp in Vendor/.
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let package = Package(
  name: "KeeperLive",
  platforms: [.macOS("14.4")],
  dependencies: [.package(path: "Vendor/transcribe.cpp/bindings/swift"), .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
  targets: [
    // everything but the window: the mic, the model, and the logic that turns sound into lines
    .target(name: "KeeperCore", dependencies: [.product(name: "TranscribeCpp", package: "swift")], swiftSettings: v5),
    .executableTarget(name: "KeeperLive", dependencies: ["KeeperCore", .product(name: "Sparkle", package: "Sparkle")], swiftSettings: v5),
    // the same transcription on an audio file, to test and measure it without a mic
    .executableTarget(name: "keeperlive-transcribe", dependencies: ["KeeperCore"], swiftSettings: v5),
    // what Claude starts to reach the open app
    .executableTarget(name: "keeperlive-mcp", dependencies: ["KeeperCore"], swiftSettings: v5),
    .testTarget(name: "KeeperCoreTests", dependencies: ["KeeperCore"], swiftSettings: v5),
  ]
)
