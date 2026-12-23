// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IndexKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "IndexKit", targets: ["IndexKit"]),
        .executable(name: "index-bench", targets: ["IndexBench"]),
    ],
    dependencies: [
        // SQLite + FTS5. Builds on macOS, iOS and Linux (verified by the Linux prototype, ADR 0005).
        .package(url: "https://github.com/groue/GRDB.swift.git", "7.0.0"..<"8.0.0"),
        // SHA-256 of file contents (the same dependency as LockKit; CryptoKit is Apple only).
        .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0"..<"5.0.0"),
        .package(path: "../VaultKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../TasksKit"),
    ],
    targets: [
        .target(
            name: "IndexKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto"),
                "VaultKit", "MarkdownKit", "TasksKit",
            ]
        ),
        .executableTarget(name: "IndexBench", dependencies: ["IndexKit", "VaultKit"]),
        .testTarget(name: "IndexKitTests", dependencies: ["IndexKit", "VaultKit", "MarkdownKit", "TasksKit"]),
    ]
)
