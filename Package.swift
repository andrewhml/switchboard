// swift-tools-version: 6.2
import PackageDescription

// Everything runs on the main actor, so key presses, lights and jumps never overlap by accident.
let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "switchboard",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SwitchboardCore", swiftSettings: main),
        .executableTarget(name: "switchboard", dependencies: ["SwitchboardCore"], swiftSettings: main),
        .testTarget(name: "SwitchboardTests", dependencies: ["SwitchboardCore"], swiftSettings: main),
    ]
)
