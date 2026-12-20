import Foundation
import Testing

/// Guards #985: the sync indicator in the status bar draws its icon and progress indicator in the foreground
/// of its button (the text colour of the status bar), in every state, with no state colour of its own.
@Suite("Sync indicator: icon in the text colour")
struct SyncIconColorSourceTests {
    private static func source() throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot
            .appendingPathComponent("Apps/Note62-macOS/SyncViews.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("The pill applies no state colour to its icon")
    func noStateColour() throws {
        let text = try Self.source()
        #expect(!text.contains("PillStyle"))
        #expect(!text.contains("style.dot"))
        #expect(!text.contains("Color(hex"))
        #expect(!text.contains("chrome.danger"))
        #expect(!text.contains("chrome.accent"))
    }
}
