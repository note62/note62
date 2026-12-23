// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ViewsKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "ViewsKit", targets: ["ViewsKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../IndexKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(name: "ViewsKit", dependencies: ["VaultKit", "MarkdownKit", "IndexKit", "TasksKit"]),
        .testTarget(
            name: "ViewsKitTests", dependencies: ["ViewsKit", "VaultKit", "MarkdownKit", "IndexKit", "TasksKit"],
            exclude: ["Golden"]),
    ]
)
