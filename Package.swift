// swift-tools-version: 6.2
import PackageDescription

// Everything runs on the main actor, so key presses, lights and jumps never overlap by accident.
let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "codex-micro-rex",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MicroRex", swiftSettings: main),
        .executableTarget(name: "codex-micro-rex", dependencies: ["MicroRex"], swiftSettings: main),
        .testTarget(name: "MicroRexTests", dependencies: ["MicroRex"], swiftSettings: main),
    ]
)
