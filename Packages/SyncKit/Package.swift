// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SyncKit", targets: ["SyncKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit")
    ],
    targets: [
        .target(name: "SyncKit", dependencies: [.product(name: "VaultKit", package: "VaultKit")]),
        .testTarget(name: "SyncKitTests", dependencies: ["SyncKit"]),
    ]
)
