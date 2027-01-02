import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// The list of the views of tasks and what the place Tasks of the iPhone and the iPad shows over it (#1722).
@MainActor
@Suite struct TasksPlaceTests {
    private let monday = TaskDate(year: 2026, month: 12, day: 7)
    private let tuesday = TaskDate(year: 2026, month: 12, day: 8)

    private func source(_ path: String) throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: The list

    @Test func theMacTheIPhoneAndTheIPadHaveOneList() throws {
        #expect(
            TaskViewKind.listed == [
                .today, .byArea, .byPriority, .overdue, .inProgress, .upcoming, .noDate, .postponed, .done,
            ])
        #expect(
            TaskViewKind.listed.map(TaskViewTitle.string) == [
                "Today", "By Area", "By Priority", "Overdue", "In Progress", "Upcoming", "No Date", "Postponed", "Done",
            ])
        #expect(NewViewKind.listedTaskViews.map { TaskViewTitle.string($0) } == ["Kanban", "Calendar"])
        for file in ["Apps/Note62-macOS/SidebarSections.swift", "Apps/Note62-iOS/TaskViewsList.swift"] {
            let text = try source(file)
            #expect(text.contains("ForEach(TaskViewKind.listed"), "\(file)")
            #expect(text.contains("ForEach(NewViewKind.listedTaskViews"), "\(file)")
            #expect(text.contains("taskCounts.count(of: kind)"), "\(file)")
        }
    }

    @Test func everyViewHasItsOwnCount() {
        let counts = TaskViewCounts(
            today: 1, overdue: 4, inProgress: 5, upcoming: 6, noDate: 7, done: 9, byArea: 2, byPriority: 3,
            highPriority: 99, postponed: 8)
        #expect(TaskViewKind.listed.map { counts.count(of: $0) } == [1, 2, 3, 4, 5, 6, 7, 8, 9])
        #expect(counts.count(of: .tag("home")) == nil)
    }

    @Test func aZeroIsShownForTheViewsAndHiddenForFolders() {
        #expect(RowCount.shown(0, showsZero: true) == 0)
        #expect(RowCount.shown(0, showsZero: false) == nil)
        #expect(RowCount.shown(3, showsZero: false) == 3)
        #expect(RowCount.shown(nil, showsZero: true) == nil)
    }

    // MARK: What is shown

    @Test func tasksStartWithTodayOverTheList() {
        var place = TasksPlace()
        #expect(place.path == [.view(.today)] && place.showsToday)
        // The first day that is seen is no new day.
        place.path = [.view(.byArea)]
        place.follow(monday)
        #expect(place.path == [.view(.byArea)])
    }

    @Test func duringTheDayTheLastViewStaysAndANewDayShowsToday() {
        for route in [TasksRoute.view(.byArea), .fixed(.taskBoard), .saved("Garden"), .habit("Habits/Reading.md")] {
            var place = TasksPlace()
            place.follow(monday)
            place.path = [route]
            place.follow(monday)
            #expect(place.path == [route] && !place.showsToday)
            place.follow(tuesday)
            #expect(place.path == [.view(.today)])
        }
        var atTheList = TasksPlace()
        atTheList.follow(monday)
        atTheList.showList()
        atTheList.follow(monday)
        #expect(atTheList.path.isEmpty)
        atTheList.follow(nil)
        #expect(atTheList.path.isEmpty)
        atTheList.follow(tuesday)
        #expect(atTheList.path == [.view(.today)])
    }

    @Test func aNewDayLeavesAnOpenNoteAndPutsTodayUnderIt() {
        var place = TasksPlace()
        place.follow(monday)
        place.path = [.view(.upcoming), .note]
        place.follow(tuesday)
        #expect(place.path == [.view(.today), .note])
    }

    @Test func aSecondTapGoesToTheListWhichMarksWhatWasOpenedLast() {
        var place = TasksPlace()
        #expect(place.marked == .view(.today))
        place.path = [.view(.overdue), .note]
        place.showList()
        #expect(place.path.isEmpty && !place.showsToday)
        #expect(place.marked == .view(.overdue))
        // A note alone on the list (opened from outside) is no row of it.
        place.path = [.note]
        #expect(place.marked == .view(.overdue))
        place.showToday()
        #expect(place.marked == .view(.today) && place.showsToday)
    }

    // MARK: A saved view inside Tasks

    private func cards(_ model: ViewPanelModel) -> [String] {
        guard case .kanban(let board)? = model.result else { return [] }
        return board.lanes.flatMap { $0.cards.map(\.title) }
    }

    @Test func aDetachedSavedViewReadsTheTasksOfTheShownOne() async throws {
        let folder = try TempFolder()
        try folder.write("Garden/Spring.md", "- [ ] Order seeds\n- [@] Fix the water barrel\n")
        try folder.write("Home.md", "- [ ] Call the plumber\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let store = SavedViewStore(vault: session.vault)
        try store.save(SavedView(name: "Garden", definitionText: "type: kanban\nitems: tasks\nsource: folder:Garden"))
        let model = try #require(session.detachedViewModel(saved: "Garden"))
        await session.reload(detached: model)
        #expect(session.openView == nil && session.tabs.isEmpty)
        #expect(model.title == "Garden" && !model.isNotSaved)
        #expect(Set(cards(model)) == ["Order seeds", "Fix the water barrel"])

        session.openSavedView("Garden")
        let shown = try #require(session.openView)
        // The tab reads its view by itself.
        #expect(await eventually { cards(shown) == cards(model) })
        #expect(shown !== model)
    }

    @Test func aDetachedSavedViewFollowsItsFile() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "- [ ] Order seeds\n")
        try folder.write("Home/Repairs.md", "- [ ] Call the plumber\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let store = SavedViewStore(vault: session.vault)
        try store.save(SavedView(name: "Mine", definitionText: "type: kanban\nitems: tasks"))
        let model = try #require(session.detachedViewModel(saved: "Mine"))
        await session.reload(detached: model)
        #expect(cards(model).count == 2)
        try store.save(SavedView(name: "Mine", definitionText: "type: kanban\nitems: tasks\nsource: folder:Home"))
        await session.reload(detached: model)
        #expect(cards(model) == ["Call the plumber"])
        // Deleted elsewhere: it stays shown as not saved, as the view of a tab.
        try store.delete(name: "Mine")
        await session.reload(detached: model)
        #expect(model.isNotSaved && model.hasBeenSaved)
        #expect(cards(model) == ["Call the plumber"])
        #expect(session.detachedViewModel(saved: "Mine") == nil)
    }
}
