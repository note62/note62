// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SyncKit", targets: ["SyncKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../LockKit"),
        // CryptoKit je jen na Apple; swift-crypto má stejné API na Linuxu (stejně jako v LockKitu).
        .package(url: "https://github.com/apple/swift-crypto.git", "3.10.0"..<"4.0.0"),
    ],
    targets: [
        .target(
            name: "SyncKit",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "LockKit", package: "LockKit"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "SyncKitTests", dependencies: ["SyncKit"]),
    ]
)
