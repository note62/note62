import Foundation
import Testing

/// Guards #956: the task rows of the sidebar share one icon color and one count color, with no per-row tint
/// and no red count for overdue tasks.
@Suite("Sidebar task rows: one color")
struct SidebarTaskRowColorSourceTests {
    private static func source() throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot
            .appendingPathComponent("Apps/Note62-macOS/SidebarSections.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("Task rows take no per-row tint or alert")
    func noPerRowTint() throws {
        let text = try Self.source()
        #expect(!text.contains("tint:"))
        #expect(!text.contains("alert"))
        #expect(!text.contains("dangerText"))
    }
}
