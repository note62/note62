// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntelligenceKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "IntelligenceKit", targets: ["IntelligenceKit"])
    ],
    dependencies: [
        .package(path: "../AgentKit"),
        .package(path: "../VaultKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(name: "IntelligenceKit", dependencies: ["AgentKit", "MarkdownKit", "TasksKit"]),
        .testTarget(name: "IntelligenceKitTests", dependencies: ["IntelligenceKit", "AgentKit", "VaultKit"]),
    ]
)
