// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MCPKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "MCPKit", targets: ["MCPKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../IndexKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(
            name: "MCPKit",
            dependencies: [
                "VaultKit", "TasksKit", "MarkdownKit",
                .product(name: "IndexKit", package: "IndexKit"),
            ]),
        .testTarget(name: "MCPKitTests", dependencies: ["MCPKit", "VaultKit", "IndexKit", "TasksKit", "MarkdownKit"]),
    ]
)
