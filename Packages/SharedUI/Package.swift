// swift-tools-version: 6.0
// ci: apple-only (AppKit/UIKit/WebKit/SwiftUI; not built on Linux, see scripts/packages.py)
import PackageDescription

let package = Package(
    name: "SharedUI",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"]),
        .executable(name: "shared-ui-bench", targets: ["SharedUIBench"]),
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
        .package(path: "../IconKit"),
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
                .product(name: "IconKit", package: "IconKit"),
                .product(name: "IconKitUI", package: "IconKit"),
            ]),
        // Measures what the window of a vault does (start, switching notes, memory); see docs/21 and scripts/bench-vault.sh.
        .executableTarget(
            name: "SharedUIBench",
            dependencies: ["SharedUI", .product(name: "VaultKit", package: "VaultKit")]),
        .testTarget(
            name: "SharedUITests",
            dependencies: [
                "SharedUI", .product(name: "SyncKit", package: "SyncKit"),
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
                .product(name: "AgentKit", package: "AgentKit"),
                .product(name: "IntelligenceKit", package: "IntelligenceKit"),
                .product(name: "LockKit", package: "LockKit"),
            ]),
    ]
)
