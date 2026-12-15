// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "gen-vault",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "gen-vault", targets: ["gen-vault"]),
        .library(name: "GenVaultCore", targets: ["GenVaultCore"]),
    ],
    targets: [
        .target(name: "GenVaultCore"),
        .executableTarget(name: "gen-vault", dependencies: ["GenVaultCore"]),
        .testTarget(name: "GenVaultCoreTests", dependencies: ["GenVaultCore"]),
    ],
    swiftLanguageModes: [.v6]
)
