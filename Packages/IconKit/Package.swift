// swift-tools-version: 6.0
import PackageDescription

// `IconKit` is the list of icons (`AppIcon`) and builds everywhere, so that the logic of EditorKit can name an icon on
// Linux, too. `IconKitUI` draws them (SwiftUI, AppKit, UIKit) and holds the bundled Lucide assets; it exists only
// where the Apple frameworks do. The manifest is evaluated on the host, which is a Mac for every Apple build.
var products: [Product] = [.library(name: "IconKit", targets: ["IconKit"])]
var targets: [Target] = [
    .target(name: "IconKit"),
    .testTarget(name: "IconKitTests", dependencies: ["IconKit"]),
]

#if os(macOS)
products.append(.library(name: "IconKitUI", targets: ["IconKitUI"]))
targets += [
    .target(name: "IconKitUI", dependencies: ["IconKit"], resources: [.copy("Icons"), .process("Resources")]),
    .testTarget(name: "IconKitUITests", dependencies: ["IconKitUI"]),
]
#endif

let package = Package(
    name: "IconKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: products,
    targets: targets
)
