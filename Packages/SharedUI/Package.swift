// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SharedUI",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../EditorKit"),
    ],
    targets: [
        .target(
            name: "SharedUI",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "EditorKit", package: "EditorKit"),
            ]),
        .testTarget(name: "SharedUITests", dependencies: ["SharedUI"]),
    ]
)
