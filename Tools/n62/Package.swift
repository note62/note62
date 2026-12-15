// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "n62",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "n62", targets: ["n62"]),
        .library(name: "N62CLI", targets: ["N62CLI"]),
    ],
    dependencies: [
        // Command line parsing (the only dependency of this tool outside the repository, see README).
        .package(url: "https://github.com/apple/swift-argument-parser.git", "1.5.0"..<"2.0.0"),
        .package(path: "../../Packages/VaultKit"),
        .package(path: "../../Packages/IndexKit"),
        .package(path: "../../Packages/TasksKit"),
        .package(path: "../../Packages/LockKit"),
    ],
    targets: [
        .target(
            name: "N62CLI",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                "VaultKit", "IndexKit", "TasksKit", "LockKit",
            ]
        ),
        .executableTarget(name: "n62", dependencies: ["N62CLI"]),
        .testTarget(
            name: "N62CLITests",
            dependencies: ["N62CLI", "VaultKit", "LockKit", "TasksKit"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
