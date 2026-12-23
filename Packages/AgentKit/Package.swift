// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "AgentKit", targets: ["AgentKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../IndexKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(name: "AgentKit", dependencies: ["VaultKit", "IndexKit", "TasksKit"]),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "VaultKit", "IndexKit", "TasksKit"]),
    ]
)
