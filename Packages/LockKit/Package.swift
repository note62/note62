// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LockKit",
    platforms: [.macOS("26.0"), .iOS(.v18)],
    products: [
        .library(name: "LockKit", targets: ["LockKit"])
    ],
    dependencies: [
        // CryptoKit je jen na Apple; swift-crypto má stejné API na Linuxu (obsahuje HPKE a v `_CryptoExtras` PBKDF2).
        .package(url: "https://github.com/apple/swift-crypto.git", "3.10.0"..<"4.0.0")
    ],
    targets: [
        .target(
            name: "LockKit",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "LockKitTests", dependencies: ["LockKit"]),
    ]
)
