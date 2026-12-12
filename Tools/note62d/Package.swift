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
        // WebSocket for the change notifications (docs/13, `notify`).
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", "2.0.0"..<"3.0.0"),
        .package(path: "../../Packages/MCPKit"),
        .package(path: "../../Packages/VaultKit"),
        .package(path: "../../Packages/IndexKit"),
        .package(path: "../../Packages/TasksKit"),
        // The version history of the writes of agents (docs/13) and, in the tests, the sync client of the app.
        .package(path: "../../Packages/SyncKit"),
    ],
    targets: [
        // Everything but `main`, so the tests can drive the server without a socket.
        .target(
            name: "Note62dKit",
            dependencies: [
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                "MCPKit", "VaultKit", "IndexKit", "TasksKit", "SyncKit",
            ]),
        .executableTarget(name: "note62d", dependencies: ["Note62dKit"]),
        .testTarget(
            name: "Note62dKitTests",
            dependencies: [
                "Note62dKit", "MCPKit", "VaultKit", "IndexKit", "TasksKit", "SyncKit",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HummingbirdWSClient", package: "hummingbird-websocket"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
