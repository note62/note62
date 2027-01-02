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

    /// The same in the window under the icon in the menu bar: under Today and in the results of its search (#1743).
    @Test(arguments: ["MenuWindowTasks", "MenuWindowSearch"])
    func theMenuWindowNeverUsesTheMarkdownOfTheText(file: String) throws {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/\(file).swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains(".textParts(of: row)") && text.contains("TaskLinkText(parts"))
        #expect(text.contains(".menuWindowTaskLinks(parts"), "a click on a label opens the link")
        let raw = text.components(separatedBy: "\n").filter { $0.contains("task.text") }
        #expect(raw.isEmpty, "task.text is Markdown: \(raw)")
    }

    /// A link in the text is underlined on the Mac too, in the main window and in the window of the menu bar (#1752).
    /// Only the color is hard to see in some themes.
    @Test func theLinksOfTheTextAreUnderlinedOnTheMac() throws {
        let row = try Self.source("Note62-macOS")
        let start = try #require(row.range(of: "if part.isLink"))
        let end = try #require(row.range(of: "result += piece", range: start.upperBound..<row.endIndex))
        let link = row[start.upperBound..<end.lowerBound]
        #expect(link.contains("underlineStyle = .single"), "the main window: \(link)")
        #expect(link.contains("foregroundColor = chrome.accentText"), "the color stays")
        #expect(row.components(separatedBy: "underlineStyle").count == 2, "only links are underlined")

        for file in ["MenuWindowTasks", "MenuWindowSearch"] {
            let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/\(file).swift")
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains("TaskLinkText(parts, linkColor: chrome.accentText)"), "\(file)")
        }
    }
}
