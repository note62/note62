import Foundation
import Testing

@testable import ViewsKit

/// The blocks of `Fixtures/ViewsVault/Notes/Pohledy.md`, evaluated as written in the note over the fixture vault
/// (reference day 2026-12-10): what a user sees in the window and in the preview of that note.
@Suite struct FixtureScenarioTests {
    private func blocks() throws -> [ViewBlock] {
        let text = try String(
            contentsOf: TestVault.fixture.appendingPathComponent("Notes/Pohledy.md"), encoding: .utf8)
        return ViewBlock.find(in: text)
    }

    private func result(_ index: Int) async throws -> ViewResult {
        let blocks = try blocks()
        guard case .success(let definition) = blocks[index].definition else {
            Issue.record("block \(index) has an error")
            throw ViewEditError.unknownLane("")
        }
        let env = try TestVault()
        let evaluated = try await env.engine().evaluate(definition)
        withExtendedLifetime(env) {}
        return evaluated
    }

    @Test func theTableOfProjectsGroupsFiltersAndTotals() async throws {
        guard case .table(let table) = try await result(0) else {
            Issue.record("not a table")
            return
        }
        // `status != done` leaves out the roof but keeps the project without any `status`
        #expect(table.rowCount == 6 && !table.rows.map(\.title).contains("Střecha"))
        #expect(table.groups.map(\.key.displayText) == ["dům", "práce", "sport", ""])
        #expect(
            table.groups.map { $0.rows.map(\.title) } == [
                ["Zahrada", "Text v uvozovkách"], ["Web"], ["Kolo", "Bez stavu"], ["Starý nápad"],
            ])
        #expect(table.totals.map(\.value) == [.number(1749.5), .number(437.375)])
    }

    @Test func theKanbanOfProjectsKeepsItsLanesAndWarnsAboutTheLimit() async throws {
        guard case .kanban(let board) = try await result(1) else {
            Issue.record("not a kanban")
            return
        }
        #expect(board.lanes.map(\.id) == ["idea", "active", "done", nil])
        #expect(board.lanes.map(\.cards.count) == [2, 3, 1, 1])
        #expect(board.lanes.map(\.isOverLimit) == [false, true, false, false])
    }

    @Test func theKanbanOfTasksByTagTakesTheTasksOfTheVault() async throws {
        guard case .kanban(let board) = try await result(2) else {
            Issue.record("not a kanban")
            return
        }
        #expect(board.lanes.map(\.id) == ["k-udělání", "čeká", "hotovo"])
        #expect(
            board.lanes.map { $0.cards.map(\.title) } == [
                ["Objednat dlaždice", "Koupit semínka"], ["Postavit záhon", "Bez termínu s tagem"], ["Odeslat fakturu"],
            ])
    }

    @Test func theCalendarShowsTheMonthOfTheReferenceDay() async throws {
        guard case .calendar(let calendar) = try await result(3) else {
            Issue.record("not a calendar")
            return
        }
        #expect(calendar.days.count == 31 && calendar.days.first?.date == day(2026, 12, 1))
        let today = try #require(calendar.day(referenceToday))
        #expect(today.isToday && today.timed.map(\.text) == ["Objednat dlaždice"])
        #expect(today.allDay.map(\.text) == ["Vynést bioodpad"])
        #expect(calendar.days.filter { $0.dailyNote != nil }.map(\.date) == [day(2026, 12, 10), day(2026, 12, 12)])
        #expect(calendar.undated.map(\.text) == ["Bez termínu a bez tagu", "Bez termínu s tagem"])
    }

    @Test func theWrongBlocksAreReportedAndTheExampleIsNotABlock() throws {
        let all = try blocks()
        #expect(all.count == 6)
        // an unknown key and a missing type: both are errors with a position in the block
        for index in [4, 5] {
            guard case .failure(let error) = all[index].definition else {
                Issue.record("block \(index) should be an error")
                continue
            }
            #expect(error.line >= 1)
        }
    }
}
