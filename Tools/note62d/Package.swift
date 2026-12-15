// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "note62d",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "note62d", targets: ["note62d"]),
        .library(name: "Note62dKit", targets: ["Note62dKit"]),
    ],
    dependencies: [
        // HTTP server (docs/13, ADR 0005).
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", "2.0.0"..<"3.0.0"),
        // WebSocket for the change notifications (docs/13, `notify`).
        .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", "2.0.0"..<"3.0.0"),
        // The start-up check of the SQLite capabilities (the same version range as IndexKit).
        .package(url: "https://github.com/groue/GRDB.swift.git", "7.0.0"..<"8.0.0"),
        .package(path: "../../Packages/MCPKit"),
        .package(path: "../../Packages/VaultKit"),
        .package(path: "../../Packages/IndexKit"),
        .package(path: "../../Packages/TasksKit"),
        // The version history of the writes of agents (docs/13) and, in the tests, the sync client of the app.
        .package(path: "../../Packages/SyncKit"),
        // The remote agent client of the app, in the tests only (the integration test of the client against the server).
        .package(path: "../../Packages/AgentKit"),
    ],
    targets: [
        // Everything but `main`, so the tests can drive the server without a socket.
        // A few calls that Swift cannot reach on Linux (`pipe2`, closing every descriptor in a spawned process).
        .target(name: "CNote62d"),
        .target(
            name: "Note62dKit",
            dependencies: [
                "CNote62d",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                .product(name: "GRDB", package: "GRDB.swift"),
                "MCPKit", "VaultKit", "IndexKit", "TasksKit", "SyncKit",
            ]),
        .executableTarget(name: "note62d", dependencies: ["Note62dKit"]),
        .testTarget(
            name: "Note62dKitTests",
            dependencies: [
                "Note62dKit", "MCPKit", "VaultKit", "IndexKit", "TasksKit", "SyncKit", "AgentKit",
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HummingbirdWSClient", package: "hummingbird-websocket"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
