import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// The summary in the status bar of a board and of the calendar is counted from what the view shows (docs/09).
/// Today in these tests is 2026-12-10.
@MainActor
struct ViewSummaryTests {
    private static let plan =
        """
        # Plan

        - [ ] Otevřený @2026-12-12
        - [ ] Po termínu @2026-12-05
        - [@] Rozpracovaný @2026-12-20
        - [x] Hotový @2026-12-12
        - [x] Hotový dřív @2026-12-02
        - [-] Zrušený @2026-12-13
        - [ ] Bez termínu
        - [ ] Leden @2027-01-10
        - [ ] Opakovaný @2026-12-11 every week

        """

    private func open(
        _ block: String, defaults: UserDefaults = TestDefaults("ViewSummaryTests").defaults
    ) async throws -> (ViewPanelModel, TempFolder) {
        let folder = try TempFolder()
        try folder.write("T/Plan.md", Self.plan)
        let session = try await makeIndexedSession(folder)
        session.now = { Date(timeIntervalSince1970: 1_796_904_000) }
        guard case .success(let definition) = ViewDefinition.parse(block: block) else {
            throw ViewEditError.unknownLane("")
        }
        let model = ViewPanelModel(
            vault: session.vault, index: session.index, definition: definition, now: session.now, defaults: defaults)
        await model.reload()
        return (model, folder)
    }

    @Test func aBoardOfTasksCountsTheCardsOfItsLanesByState() async throws {
        let (model, folder) = try await open("type: kanban\nitems: tasks\nby: state")
        defer { withExtendedLifetime(folder) {} }
        guard case .board(let summary)? = ViewSummary.make(for: model),
            case .kanban(let board)? = model.result
        else {
            Issue.record("no board summary")
            return
        }
        // The same cards the board draws: every card of every lane is counted once, by the state of its task.
        let cards = board.lanes.flatMap(\.cards)
        #expect(summary.isTasks)
        #expect(summary.cards == cards.count)
        #expect(summary.open == cards.filter { $0.taskState == .open }.count)
        #expect(summary.inProgress == cards.filter { $0.taskState == .inProgress }.count)
        #expect(summary.done == cards.filter { $0.taskState == .done }.count)
        #expect(summary.open == 5)
        #expect(summary.inProgress == 1)
        #expect(summary.done == 2)
        #expect(summary.filter == nil)
    }

    @Test func aFilteredBoardNamesTheFilter() async throws {
        let (model, folder) = try await open(
            "type: kanban\nitems: tasks\nby: state\nsource: [folder:T, tag:work]")
        defer { withExtendedLifetime(folder) {} }
        guard case .board(let summary)? = ViewSummary.make(for: model) else {
            Issue.record("no board summary")
            return
        }
        #expect(summary.filter == "T, #work")
    }

    @Test func filtersOfTheDefinitionAreWrittenAsConditions() throws {
        let definition = ViewDefinition(
            source: ViewSource(tags: ["práce"]),
            filters: [
                ViewFilter(field: "priority", condition: .equals("high")),
                ViewFilter(field: "due", condition: .isNotEmpty),
            ],
            layout: .calendar(CalendarLayout()))
        #expect(ViewFilterText.describe(definition) == "#práce, priority = high, due ≠ ∅")
        #expect(ViewFilterText.describe(ViewDefinition(layout: .calendar(CalendarLayout()))) == nil)
    }

    @Test func theCalendarCountsTheTasksOfTheMonthAndHidesTheFinishedOnes() async throws {
        let (model, folder) = try await open("type: calendar")
        defer { withExtendedLifetime(folder) {} }
        guard case .calendar(let summary)? = ViewSummary.make(for: model),
            let shown = model.displayedCalendar
        else {
            Issue.record("no calendar summary")
            return
        }
        // The summary agrees with the calendar on screen: the entries of the days of December, the undated list.
        let december = shown.days.filter { $0.date.month == 12 && $0.date.year == 2026 }.flatMap(\.entries)
        #expect(summary.tasks == december.filter { !$0.isPreview }.count)
        #expect(summary.undated == shown.undated.count)
        #expect(summary.month.description == "2026-12-01")
        // Open, overdue (2026-12-05), in progress, a repeated one: the finished and the January one are not here.
        #expect(summary.tasks == 4)
        #expect(summary.overdue == 1)
        #expect(summary.undated == 1)
        #expect(summary.hiddenFinished == 3)
    }

    @Test func showingTheFinishedTasksCountsThemAndHidesNothing() async throws {
        let defaults = TestDefaults("ViewSummaryTests").defaults
        let (model, folder) = try await open("type: calendar", defaults: defaults)
        defer { withExtendedLifetime(folder) {} }
        model.showsFinishedTasks = true
        guard case .calendar(let summary)? = ViewSummary.make(for: model) else {
            Issue.record("no calendar summary")
            return
        }
        #expect(summary.tasks == 7)
        #expect(summary.hiddenFinished == 0)
        #expect(summary.overdue == 1)
    }

    @Test func anotherMonthCountsItsOwnTasks() async throws {
        let (model, folder) = try await open("type: calendar")
        defer { withExtendedLifetime(folder) {} }
        await model.showMonth(offset: 1)
        guard case .calendar(let summary)? = ViewSummary.make(for: model) else {
            Issue.record("no calendar summary")
            return
        }
        #expect(summary.month.description == "2027-01-01")
        #expect(summary.tasks >= 1)
        #expect(summary.overdue == 0)
        #expect(summary.hiddenFinished == 0)
    }

    @Test func aTableHasNoSummary() async throws {
        let (model, folder) = try await open("type: table")
        defer { withExtendedLifetime(folder) {} }
        #expect(ViewSummary.make(for: model) == nil)
    }
}
