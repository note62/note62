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
        .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0"..<"5.0.0")
    ],
    targets: [
        // Argon2 reference implementation (P-H-C/phc-winner-argon2, commit f57e61e, files unmodified; CC0 1.0 or Apache 2.0).
        // Portable `ref.c` only (no SSE, so it builds the same on arm64, x86_64 and Linux) and without threads.
        .target(
            name: "CArgon2",
            exclude: ["LICENSE"],
            sources: [
                "src/argon2.c", "src/core.c", "src/encoding.c", "src/ref.c", "src/thread.c", "src/blake2/blake2b.c",
            ],
            publicHeadersPath: "include",
            cSettings: [.define("ARGON2_NO_THREADS")]
        ),
        .target(
            name: "LockKit",
            dependencies: [
                "CArgon2",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "LockKitTests", dependencies: ["LockKit"]),
    ]
)
