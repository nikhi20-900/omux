// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacPairingFixture",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "OmuxSessions", resources: [.process("Resources")]),
        .executableTarget(name: "MacPairingFixture", dependencies: ["OmuxSessions"]),
    ]
)
