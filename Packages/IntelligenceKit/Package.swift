// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntelligenceKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "IntelligenceKit", targets: ["IntelligenceKit"])
    ],
    dependencies: [
        .package(path: "../AgentKit"),
        .package(path: "../VaultKit"),
    ],
    targets: [
        .target(name: "IntelligenceKit", dependencies: ["AgentKit"]),
        .testTarget(name: "IntelligenceKitTests", dependencies: ["IntelligenceKit", "AgentKit", "VaultKit"]),
    ]
)
