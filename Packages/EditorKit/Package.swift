// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EditorKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "EditorKit", targets: ["EditorKit"])
    ],
    dependencies: [
        .package(path: "../MarkdownKit"),
        .package(path: "../ThemeKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(
            name: "EditorKit",
            dependencies: [
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                // The colors are only needed by the AppKit / UIKit part; the logic builds on Linux without it.
                .product(name: "ThemeKit", package: "ThemeKit", condition: .when(platforms: [.macOS, .iOS])),
            ],
            resources: [.process("Resources")]),
        .testTarget(
            name: "EditorKitTests",
            dependencies: [
                "EditorKit",
                .product(name: "ThemeKit", package: "ThemeKit", condition: .when(platforms: [.macOS, .iOS])),
            ]),
    ]
)
