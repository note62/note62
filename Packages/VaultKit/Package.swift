// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VaultKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "VaultKit", targets: ["VaultKit"])
    ],
    dependencies: [
        // CryptoKit is Apple only; swift-crypto has the same API on Linux (like LockKit).
        .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0"..<"5.0.0")
    ],
    targets: [
        .target(
            name: "VaultKit",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
            ]),
        .testTarget(name: "VaultKitTests", dependencies: ["VaultKit"]),
    ]
)
