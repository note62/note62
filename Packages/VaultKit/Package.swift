// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "VaultKit", targets: ["VaultKit"]),
    ],
    targets: [
        .target(name: "VaultKit"),
        .testTarget(name: "VaultKitTests", dependencies: ["VaultKit"]),
    ]
)
