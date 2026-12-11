// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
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
