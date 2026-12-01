// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Versace",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "VersaceCore", path: "Sources/VersaceCore"),
        .executableTarget(name: "Versace", dependencies: ["VersaceCore"], path: "Sources/Versace"),
    ]
)
