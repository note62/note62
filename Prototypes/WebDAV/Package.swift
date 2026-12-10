// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "webdav-probe",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "webdav-probe", path: "Sources/webdav-probe")
    ]
)
