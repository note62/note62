// swift-tools-version: 6.0
// ci: apple-only (libgit2 is built for macOS only by scripts/build-libgit2.sh; see docs/11-distribuce.md)
import PackageDescription

let package = Package(
    name: "GitKit",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "GitKit", targets: ["GitKit"])
    ],
    targets: [
        // Static libgit2 without network parts (no OpenSSL, no SSH). Not in the repository: `make libgit2` builds it
        // (scripts/build-libgit2.sh) from a pinned release of github.com/libgit2/libgit2.
        .binaryTarget(name: "Clibgit2", path: "Vendor/Clibgit2.xcframework"),
        .target(name: "GitKit", dependencies: ["Clibgit2"], linkerSettings: [.linkedLibrary("iconv")]),
        .testTarget(name: "GitKitTests", dependencies: ["GitKit", "Clibgit2"]),
    ]
)
