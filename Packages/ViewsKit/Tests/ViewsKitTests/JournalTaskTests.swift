import Foundation
import Testing
import VaultKit

@testable import ViewsKit

/// The tasks of a journal are left out of the saved boards, the calendars and the task counts of tables; its notes
/// stay in the views of notes (ADR 0015).
@Suite struct JournalTaskTests {
    private func vault() throws -> TestVault {
        let env = try TestVault(copyingFixture: false)
        try env.write("Trip/2026-12-10.md", "- [ ] entry @2026-12-10\n- [x] packed\n")
        try env.write("Work.md", "- [ ] real @2026-12-10\n")
        try JournalStore(vault: env.vault).create(JournalSettings(path: "Trip"), forbidding: [])
        return env
    }

    private func evaluate(_ env: TestVault, _ definition: String) async throws -> ViewResult {
        try await env.engine().evaluate(try parseDefinition(definition))
    }

    @Test(arguments: ["", "\nsource: folder:Trip"])
    func aBoardAndACalendarHaveNoTasksOfAJournal(source: String) async throws {
        let env = try vault()
        let expected = source.isEmpty ? ["real"] : []
        guard case .kanban(let board) = try await evaluate(env, "type: kanban\nitems: tasks" + source),
            case .calendar(let calendar) = try await evaluate(env, "type: calendar" + source)
        else {
            Issue.record("not a board and a calendar")
            return
        }
        #expect(board.lanes.flatMap { $0.cards.map(\.title) } == expected)
        #expect(calendar.days.flatMap { $0.entries.map(\.text) } == expected)
    }

    @Test func aTableKeepsTheEntryWithoutItsTaskCounts() async throws {
        let env = try vault()
        let index = try await env.indexed().index
        let notes = try await ViewDataLoader(index: index).notes(in: ViewSource(), needs: [.tasks])
        let entry = try #require(notes.first { $0.path == "Trip/2026-12-10.md" })
        let work = try #require(notes.first { $0.path == "Work.md" })
        #expect((entry.totalTasks, entry.openTasks) == (0, 0))
        #expect((work.totalTasks, work.openTasks) == (1, 1))
    }
}
