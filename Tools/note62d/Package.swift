// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "note62d",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "note62d", targets: ["note62d"]),
        .library(name: "Note62dKit", targets: ["Note62dKit"]),
    ],
    dependencies: [
        // HTTP server (docs/13, ADR 0005).
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", "2.0.0"..<"3.0.0"),
        .package(path: "../../Packages/MCPKit"),
        .package(path: "../../Packages/VaultKit"),
        .package(path: "../../Packages/IndexKit"),
        .package(path: "../../Packages/TasksKit"),
    ],
    targets: [
        // Everything but `main`, so the tests can drive the server without a socket.
        .target(
            name: "Note62dKit",
            dependencies: [
                .product(name: "Hummingbird", package: "hummingbird"),
                "MCPKit", "VaultKit", "IndexKit", "TasksKit",
            ]),
        .executableTarget(name: "note62d", dependencies: ["Note62dKit"]),
        .testTarget(
            name: "Note62dKitTests",
            dependencies: [
                "Note62dKit", "MCPKit", "VaultKit", "IndexKit", "TasksKit",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
