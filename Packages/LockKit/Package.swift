// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LockKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "LockKit", targets: ["LockKit"]),
    ],
    targets: [
        .target(name: "LockKit"),
        .testTarget(name: "LockKitTests", dependencies: ["LockKit"]),
    ]
)
