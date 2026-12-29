import Foundation
import Testing

/// A view of the Mac window must not ask for the state of the editor again and again (#1454): a fast `TimelineView`
/// keeps the hosting view laying out all the time, and the editor reports its caret by itself.
@Suite struct NoPollingSourceTests {
    private static func source(_ name: String) throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test(arguments: ["StatusBarView.swift", "OutlinePanel.swift", "AgentPanelView.swift"])
    func theViewOfTheCaretDoesNotPoll(name: String) throws {
        let source = try Self.source(name)
        #expect(!source.contains("by: 0.25"))
        #expect(!source.contains(".milliseconds(250)"))
        #expect(!source.contains("editor.selection"))
    }
}
