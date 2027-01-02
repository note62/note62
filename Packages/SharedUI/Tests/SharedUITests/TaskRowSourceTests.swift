import Foundation
import Testing

/// The row of a task of the Mac, and of the iPhone and the iPad (docs/07, docs/09 "Tasks"). The app targets have no
/// tests, so their source is read.
@Suite struct TaskRowSourceTests {
    private static func source(_ app: String) throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/\(app)/TaskRowView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A link in the text is shown and spoken by its label (#1720, #1739).
    @Test(arguments: ["Note62-iOS", "Note62-macOS"])
    func theRowNeverUsesTheMarkdownOfTheText(app: String) throws {
        let text = try Self.source(app)
        #expect(text.contains(".textParts(of: row)"), "the text of the row comes from TaskViewModel.textParts(of:)")
        #expect(text.contains(".spokenText"), "VoiceOver gets the text with the labels of the links")
        let raw = text.components(separatedBy: "\n").filter { $0.contains("task.text") }
        #expect(raw.isEmpty, "task.text is Markdown: \(raw)")
    }
}
