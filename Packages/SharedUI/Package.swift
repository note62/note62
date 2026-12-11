// swift-tools-version: 6.0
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
        .package(path: "../TasksKit"),
        .package(path: "../LockKit"),
        .package(path: "../ThemeKit"),
        .package(path: "../AgentKit"),
    ],
    targets: [
        .target(
            name: "SharedUI",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "EditorKit", package: "EditorKit"),
                .product(name: "IndexKit", package: "IndexKit"),
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "LockKit", package: "LockKit"),
                .product(name: "ThemeKit", package: "ThemeKit"),
                .product(name: "AgentKit", package: "AgentKit"),
            ]),
        .testTarget(
            name: "SharedUITests",
            dependencies: ["SharedUI", .product(name: "AgentKit", package: "AgentKit")]),
    ]
)
