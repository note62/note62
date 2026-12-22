// swift-tools-version: 6.0
import PackageDescription

// The icons are drawn by IconKitUI, which exists where the Apple frameworks do (the manifest runs on the host: a Mac for
// every Apple build). The logic names icons with `IconKit` only and builds on Linux.
var drawingDependencies: [Target.Dependency] = []
#if os(macOS)
drawingDependencies.append(.product(name: "IconKitUI", package: "IconKit"))
#endif

let package = Package(
    name: "EditorKit",
    defaultLocalization: "en",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "EditorKit", targets: ["EditorKit"])
    ],
    dependencies: [
        .package(path: "../MarkdownKit"),
        .package(path: "../ThemeKit"),
        .package(path: "../TasksKit"),
        .package(path: "../IconKit"),
    ],
    targets: [
        .target(
            name: "EditorKit",
            dependencies: [
                .product(name: "MarkdownKit", package: "MarkdownKit"),
                .product(name: "TasksKit", package: "TasksKit"),
                .product(name: "IconKit", package: "IconKit"),
                // The colors are only needed by the AppKit / UIKit part; the logic builds on Linux without it.
                .product(name: "ThemeKit", package: "ThemeKit", condition: .when(platforms: [.macOS, .iOS])),
            ] + drawingDependencies,
            resources: [.process("Resources")]),
        .testTarget(
            name: "EditorKitTests",
            dependencies: [
                "EditorKit",
                .product(name: "ThemeKit", package: "ThemeKit", condition: .when(platforms: [.macOS, .iOS])),
            ]),
    ]
)
