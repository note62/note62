// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IndexKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "IndexKit", targets: ["IndexKit"]),
    ],
    targets: [
        .target(name: "IndexKit"),
        .testTarget(name: "IndexKitTests", dependencies: ["IndexKit"]),
    ]
)
