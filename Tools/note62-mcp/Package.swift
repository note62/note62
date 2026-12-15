// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "note62-mcp",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "note62-mcp", targets: ["note62-mcp"])
    ],
    dependencies: [
        .package(path: "../../Packages/MCPKit"),
        .package(path: "../../Packages/VaultKit"),
        .package(path: "../../Packages/IndexKit"),
    ],
    targets: [
        .executableTarget(
            name: "note62-mcp",
            dependencies: ["MCPKit", "VaultKit", "IndexKit"])
    ],
    swiftLanguageModes: [.v6]
)
