import Foundation
import IconKit
import Testing

/// The rule of ADR 0011: every icon of the app is a Lucide icon behind `AppIcon`.
@Suite struct AppIconTests {
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("project.yml").path), url.path != "/" {
            url.deleteLastPathComponent()
        }
        return url
    }()

    private static let icons = root.appendingPathComponent("Packages/IconKit/Sources/IconKitUI/Icons")

    @Test func everyIconHasABundledAsset() {
        for icon in AppIcon.allCases {
            let svg = Self.icons.appendingPathComponent("\(icon.assetName).svg")
            #expect(FileManager.default.fileExists(atPath: svg.path), "\(icon) has no asset")
        }
    }

    @Test func noAssetIsLeftWithoutAnIcon() throws {
        let names = Set(AppIcon.allCases.map(\.assetName))
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.icons.path)
        for file in files {
            #expect(file.hasSuffix(".svg"), "\(file) is not an SVG")
            #expect(names.contains(String(file.dropLast(".svg".count))), "\(file) is not used")
        }
    }

    @Test func assetsAreSVGsWithoutCurrentColor() throws {
        for icon in AppIcon.allCases {
            let url = Self.icons.appendingPathComponent("\(icon.assetName).svg")
            let svg = try String(contentsOf: url, encoding: .utf8)
            #expect(svg.contains("<svg"), "\(icon)")
            #expect(!svg.contains("currentColor"), "\(icon) is not a fixed color")
        }
    }

    @Test func rawValuesAreUnique() {
        #expect(Set(AppIcon.allCases.map(\.rawValue)).count == AppIcon.allCases.count)
    }

    /// No view names an SF Symbol: `systemName:` and `systemImage:` do not appear in the sources of the apps and
    /// packages (outside this test). The Shortcuts tiles (`systemImageName:`) are drawn by the system.
    private static func namesASymbol(_ line: Substring) -> Bool {
        ["systemName:", "systemImage:", "systemSymbolName"].contains { line.contains($0) }
    }

    @Test func noSFSymbolIsUsed() throws {
        var found: [String] = []
        for folder in ["Apps", "Packages"] {
            let base = Self.root.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                if url.path.contains("/.build/") || url.lastPathComponent == "AppIconTests.swift" { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                for (number, line) in lines.enumerated() where Self.namesASymbol(line) {
                    found.append("\(url.lastPathComponent):\(number + 1)")
                }
            }
        }
        #expect(found.isEmpty, "SF Symbols are used at \(found.prefix(10))")
    }
}
