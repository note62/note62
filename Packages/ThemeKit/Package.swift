// swift-tools-version: 6.0
// ci: apple-only (AppKit/UIKit/WebKit/SwiftUI; not built on Linux, see scripts/packages.py)
import PackageDescription

let package = Package(
    name: "ThemeKit",
    defaultLocalization: "en",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "ThemeKit", targets: ["ThemeKit"])
    ],
    dependencies: [
        // Pinned to the 0.9.21 line (docs/11-distribuce.md); a patch release is accepted, a new minor is a decision.
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", .upToNextMinor(from: "0.9.21"))
    ],
    targets: [
        .target(
            name: "ThemeKit",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            resources: [.process("Resources")]),
        .testTarget(name: "ThemeKitTests", dependencies: ["ThemeKit"], resources: [.copy("Snapshots")]),
    ]
)
