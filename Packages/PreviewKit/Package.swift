// swift-tools-version: 6.0
// ci: apple-only (AppKit/UIKit/WebKit/SwiftUI; not built on Linux, see scripts/packages.py)
import PackageDescription

let package = Package(
    name: "PreviewKit",
    defaultLocalization: "cs",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "PreviewKit", targets: ["PreviewKit"])
    ],
    dependencies: [
        .package(path: "../IconKit"),
        // The ZIP of the Word export (the same dependency as the themes, docs/11-distribuce.md).
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", .upToNextMinor(from: "0.9.21")),
    ],
    targets: [
        .target(
            name: "PreviewKit",
            dependencies: [
                .product(name: "IconKitUI", package: "IconKit"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            resources: [
                // The JS bundle built from Web/ (`npm run bundle` there; its manifest is checked by a test).
                .copy("Resources/web"),
                // C4-PlantUML (MIT) for `!include` in diagrams, read by PlantUMLIncludeLibrary (docs/11).
                .copy("Resources/plantuml-c4"),
                .process("Resources/cs.lproj"),
                .process("Resources/en.lproj"),
            ]
        ),
        .testTarget(name: "PreviewKitTests", dependencies: ["PreviewKit"]),
    ]
)
