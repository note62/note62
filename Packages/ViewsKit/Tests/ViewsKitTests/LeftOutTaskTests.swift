import Foundation
import Testing

@testable import ViewsKit

/// The tasks the task overviews leave out (docs/07) are left out of the saved boards and calendars too.
@Suite struct LeftOutTaskTests {
    private func vault() throws -> TestVault {
        let env = try TestVault(copyingFixture: false)
        try env.write("Lists/Review.md", "- [ ] checklist @2026-12-10\n")
        try env.write("Lists/Deeper/More.md", "- [ ] deeper @2026-12-10\n")
        try env.write("Weekly.md", "---\ntask_scope: local\n---\n- [ ] own list @2026-12-10\n")
        try env.write("Work.md", "- [ ] real @2026-12-10\n")
        try env.vault.setLocalTasks("Lists", enabled: true)
        return env
    }

    private func cards(_ env: TestVault, _ definition: String) async throws -> [String] {
        let result = try await env.engine().evaluate(try parseDefinition(definition))
        switch result {
        case .kanban(let board): return board.lanes.flatMap { $0.cards.map(\.title) }.sorted()
        case .calendar(let calendar): return calendar.days.flatMap { $0.entries.map(\.text) }.sorted()
        case .table: return []
        }
    }

    @Test func aBoardHasNoTasksThatStayInTheirNotes() async throws {
        let env = try vault()
        #expect(try await cards(env, "type: kanban\nitems: tasks") == ["real"])
    }

    @Test func aCalendarHasNoTasksThatStayInTheirNotes() async throws {
        let env = try vault()
        #expect(try await cards(env, "type: calendar") == ["real"])
    }

    /// Like a `tasks` block: a view that names the folder with the role gets nothing from it.
    @Test func aViewThatNamesTheFolderGetsNothingFromIt() async throws {
        let env = try vault()
        #expect(try await cards(env, "type: kanban\nitems: tasks\nsource: folder:Lists") == [])
    }

    /// The archive shows only in a view that names it.
    @Test func theArchiveShowsOnlyInAViewThatNamesIt() async throws {
        let env = try vault()
        try env.write("Old/Done.md", "- [ ] archived @2026-12-10\n")
        try env.vault.setFolderRole(.archive, to: "Old")
        #expect(try await cards(env, "type: kanban\nitems: tasks") == ["real"])
        #expect(try await cards(env, "type: kanban\nitems: tasks\nsource: folder:Old") == ["archived"])
    }
}
