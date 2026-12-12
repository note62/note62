// swift-tools-version: 6.0
// ci: apple-only (AppKit/UIKit/WebKit/SwiftUI; not built on Linux, see scripts/packages.py)
import PackageDescription

let package = Package(
    name: "SharedUI",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../EditorKit"),
        .package(path: "../IndexKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../PreviewKit"),
        .package(path: "../TasksKit"),
        .package(path: "../ViewsKit"),
        .package(path: "../LockKit"),
        .package(path: "../MCPKit"),
        .package(path: "../ThemeKit"),
        .package(path: "../SyncKit"),
        .package(path: "../AgentKit"),
        .package(path: "../IntelligenceKit"),
    ],
    targets: [
        .target(
            name: "SharedUI",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "EditorKit", package: "EditorKit"),
                .product(name: "IndexKit", package: "IndexKit"),
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "PreviewKit", package: "PreviewKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
                .product(name: "LockKit", package: "LockKit"),
                .product(name: "MCPKit", package: "MCPKit"),
                .product(name: "ThemeKit", package: "ThemeKit"),
                .product(name: "SyncKit", package: "SyncKit"),
                .product(name: "AgentKit", package: "AgentKit"),
                .product(name: "IntelligenceKit", package: "IntelligenceKit"),
            ]),
        .testTarget(
            name: "SharedUITests",
            dependencies: [
                "SharedUI", .product(name: "SyncKit", package: "SyncKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
                .product(name: "AgentKit", package: "AgentKit"),
                .product(name: "IntelligenceKit", package: "IntelligenceKit"),
            ]),
    ]
)
