import Foundation
import Testing

/// The row of a task of the iPhone and the iPad (docs/09, "Tasks"). The app target has no tests, so its source is read.
@Suite struct TaskRowSourceTests {
    private static func source() throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-iOS/TaskRowView.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A link in the text is shown and spoken by its label (#1720).
    @Test func theRowNeverUsesTheMarkdownOfTheText() throws {
        let text = try Self.source()
        #expect(text.contains(".textParts(of: row)"), "the text of the row comes from TaskViewModel.textParts(of:)")
        let raw = text.components(separatedBy: "\n").filter { $0.contains("task.text") }
        #expect(raw.isEmpty, "task.text is Markdown: \(raw)")
    }
}
