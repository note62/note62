import Foundation
import Testing

/// A `List` keeps the first `listRowSeparatorTint` of a row, so a line with a color of the palette stays dark after a
/// switch to the light appearance (#1336). The apps draw such a line in the row (`rowLine`).
@Suite struct RowLineSourceTests {
    private static var root: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    @Test func noListTintsItsSeparators() throws {
        var files = 0
        for folder in ["Apps", "Packages/SharedUI/Sources"] {
            let base = Self.root.appendingPathComponent(folder)
            let enumerator = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                files += 1
                let text = try String(contentsOf: url, encoding: .utf8)
                let tints = text.components(separatedBy: "\n").filter {
                    !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                        && ($0.contains(".listRowSeparatorTint(") || $0.contains(".listSectionSeparatorTint("))
                }
                #expect(tints.isEmpty, "\(url.lastPathComponent): use rowLine, the list keeps the first tint")
            }
        }
        #expect(files > 50)
    }

    @Test(arguments: ["TaskRowView", "SearchResultsList", "ViewTableContent"])
    func theRowsDrawTheirLine(file: String) throws {
        let url = Self.root.appendingPathComponent("Apps/Note62-iOS/\(file).swift")
        #expect(try String(contentsOf: url, encoding: .utf8).contains(".rowLine(leading:"))
    }
}
