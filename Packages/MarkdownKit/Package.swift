// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarkdownKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "MarkdownKit", targets: ["MarkdownKit"])
    ],
    dependencies: [
        // YAML frontmatter (typed values, error positions). Pure C libyaml inside, builds on macOS, iOS and Linux.
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0")
    ],
    targets: [
        .target(name: "MarkdownKit", dependencies: [.product(name: "Yams", package: "Yams")]),
        .testTarget(name: "MarkdownKitTests", dependencies: ["MarkdownKit"]),
    ]
)
