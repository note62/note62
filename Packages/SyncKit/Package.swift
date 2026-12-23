// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "SyncKit", targets: ["SyncKit"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        // LockKit: the lock journal records, the recovery key (24 words) and the random source of the vault encryption
        // (docs/adr/0007-sifrovani-vaultu.md).
        .package(path: "../LockKit"),
        // CryptoKit je jen na Apple; swift-crypto má stejné API na Linuxu (stejně jako v LockKitu).
        .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "SyncKit",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "LockKit", package: "LockKit"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "SyncKitTests", dependencies: ["SyncKit"], exclude: ["Vectors"]),
    ]
)
