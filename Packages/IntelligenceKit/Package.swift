// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntelligenceKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "IntelligenceKit", targets: ["IntelligenceKit"]),
    ],
    targets: [
        .target(name: "IntelligenceKit"),
        .testTarget(name: "IntelligenceKitTests", dependencies: ["IntelligenceKit"]),
    ]
)
