// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TasksKit",
    platforms: [.macOS("26.0"), .iOS(.v18)],
    products: [
        .library(name: "TasksKit", targets: ["TasksKit"])
    ],
    targets: [
        .target(name: "TasksKit"),
        .testTarget(name: "TasksKitTests", dependencies: ["TasksKit"]),
    ]
)
