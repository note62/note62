// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SyncKit", targets: ["SyncKit"]),
    ],
    targets: [
        .target(name: "SyncKit"),
        .testTarget(name: "SyncKitTests", dependencies: ["SyncKit"]),
    ]
)
