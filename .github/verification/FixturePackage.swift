// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacDraftFixture",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "OmuxSessions", resources: [.process("Resources")]),
        .executableTarget(name: "MacDraftFixture", dependencies: ["OmuxSessions"]),
    ]
)
