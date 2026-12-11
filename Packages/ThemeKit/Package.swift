// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThemeKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ThemeKit", targets: ["ThemeKit"])
    ],
    targets: [
        .target(name: "ThemeKit", resources: [.process("Resources")]),
        .testTarget(name: "ThemeKitTests", dependencies: ["ThemeKit"], resources: [.copy("Snapshots")]),
    ]
)
