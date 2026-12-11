// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThemeKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ThemeKit", targets: ["ThemeKit"])
    ],
    targets: [
        .target(name: "ThemeKit"),
        .testTarget(name: "ThemeKitTests", dependencies: ["ThemeKit"], resources: [.copy("Snapshots")]),
    ]
)
