// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mikrofon",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Mikrofon"),
        .testTarget(name: "MikrofonTests", dependencies: ["Mikrofon"])
    ],
    swiftLanguageModes: [.v5]
)
