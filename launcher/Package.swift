// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GettingUpLauncher",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SetupCore"),
        .executableTarget(name: "GettingUp", dependencies: ["SetupCore"]),
        .testTarget(name: "SetupCoreTests", dependencies: ["SetupCore"]),
    ]
)
