// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SharedUI",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"]),
    ],
    targets: [
        .target(name: "SharedUI"),
        .testTarget(name: "SharedUITests", dependencies: ["SharedUI"]),
    ]
)
