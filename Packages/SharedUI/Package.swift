// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SharedUI",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "SharedUI", targets: ["SharedUI"])
    ],
    dependencies: [
        .package(path: "../VaultKit"),
        .package(path: "../EditorKit"),
        .package(path: "../IndexKit"),
        .package(path: "../MarkdownKit"),
        .package(path: "../PreviewKit"),
        .package(path: "../TasksKit"),
        .package(path: "../ViewsKit"),
        .package(path: "../LockKit"),
        .package(path: "../ThemeKit"),
        .package(path: "../ViewsKit"),
    ],
    targets: [
        .target(
            name: "SharedUI",
            dependencies: [
                .product(name: "VaultKit", package: "VaultKit"),
                .product(name: "EditorKit", package: "EditorKit"),
                .product(name: "IndexKit", package: "IndexKit"),
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "PreviewKit", package: "PreviewKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
                .product(name: "LockKit", package: "LockKit"),
                .product(name: "ThemeKit", package: "ThemeKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
            ]),
        .testTarget(
            name: "SharedUITests",
            dependencies: [
                "SharedUI", .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "ViewsKit", package: "ViewsKit"),
            ]),
    ]
)
