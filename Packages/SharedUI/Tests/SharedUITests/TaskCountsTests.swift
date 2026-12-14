import Foundation
import TasksKit
import Testing

@testable import SharedUI

@MainActor
@Suite struct TaskCountsTests {
    @Test func countsTheViewsOfTheSidebar() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        let yesterday = try #require(today.adding(days: -1))
        let tomorrow = try #require(today.adding(days: 1))
        try folder.write(
            "Tasks.md",
            """
            - [ ] due today @\(today)
            - [ ] late @\(yesterday)
            - [@] working on it @\(tomorrow)
            - [ ] later @\(tomorrow)
            - [x] done @\(today)
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts != TaskViewCounts() })
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 1, inProgress: 1, upcoming: 2, byArea: 4))
    }

    /// Every number of the sidebar is the number of tasks that the view shows when it is opened.
    @Test func everyCountIsTheNumberOfRowsOfItsView() async throws {
        let folder = try TempFolder()
        func day(_ offset: Int) throws -> TaskDate {
            try #require(TaskDate(Date(), in: .current)?.adding(days: offset))
        }
        try folder.write(
            "Tasks.md",
            """
            - [ ] due today @\(try day(0)) !!
            - [ ] late @\(try day(-1))
            - [ ] later @\(try day(3))
            - [ ] far away @\(try day(400))
            - [@] working on it @\(try day(2))
            - [@] working on it without a date !!!
            - [ ] no date
            - [ ] no date either #home
            - [x] done today !! done:\(try day(0))
            - [x] done at the start of the week done:\(try day(-6))
            - [x] done last week done:\(try day(-7))
            - [x] done without a date
            - [-] cancelled @\(try day(1)) done:\(try day(0))
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let expected = TaskViewCounts(
            today: 1, overdue: 1, inProgress: 2, upcoming: 2, noDate: 2, done: 2, byArea: 8, byPriority: 2,
            highPriority: 1)
        #expect(await eventually { session.taskCounts == expected })
        let counts = session.taskCounts
        let numbers: [(TaskViewKind, Int)] = [
            (.today, counts.today), (.overdue, counts.overdue), (.inProgress, counts.inProgress),
            (.upcoming, counts.upcoming), (.noDate, counts.noDate), (.done, counts.done), (.byArea, counts.byArea),
            (.byPriority, counts.byPriority),
        ]
        for (kind, number) in numbers {
            let model = TaskViewModel(session: session, kind: kind)
            await model.reload()
            // The Today view lists the overdue tasks too; its header and the badge count the ones due today.
            #expect(model.headerCount == number, "\(kind)")
            if kind != .today { #expect(model.count == number, "\(kind)") }
        }
    }

    /// The "Done" number follows the look back chosen in the view, and so does a view opened later.
    @Test func theDoneCountFollowsTheLookBackOfTheView() async throws {
        let folder = try TempFolder()
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 12)))
        let today = try #require(TaskDate(now, in: .current))
        func day(_ offset: Int) throws -> TaskDate { try #require(today.adding(days: offset)) }
        try folder.write(
            "Tasks.md",
            """
            - [x] today done:\(try day(0))
            - [x] last week done:\(try day(-7))
            - [x] three weeks ago done:\(try day(-21))
            - [x] two months ago done:\(try day(-60))
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.refreshTaskCounts(now: now)
        #expect(await eventually { session.taskCounts.done == 1 })

        let model = TaskViewModel(session: session, kind: .done)
        await model.reload(now: now)
        #expect(model.count == 1)
        #expect(model.headerCount == session.taskCounts.done)

        model.doneDays = 30
        #expect(session.taskDoneDays == 30)
        session.refreshTaskCounts(now: now)
        #expect(await eventually { session.taskCounts.done == 3 })
        await model.reload(now: now)
        #expect(model.headerCount == 3)
        #expect(model.headerCount == session.taskCounts.done)

        // A view opened later starts with the look back the sidebar counts.
        let reopened = TaskViewModel(session: session, kind: .done)
        #expect(reopened.doneDays == 30)
        await reopened.reload(now: now)
        #expect(reopened.headerCount == session.taskCounts.done)

        reopened.doneDays = 7
        session.refreshTaskCounts(now: now)
        #expect(await eventually { session.taskCounts.done == 1 })
    }

    @Test func theCountsFollowTheDay() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        let yesterday = try #require(today.adding(days: -1))
        let tomorrow = try #require(today.adding(days: 1))
        try folder.write(
            "Tasks.md",
            """
            - [ ] due today @\(today)
            - [ ] late @\(yesterday)
            - [ ] later @\(tomorrow)
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts != TaskViewCounts() })
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 1, inProgress: 0, upcoming: 1, byArea: 3))
        // The next day nothing changed on disk, but "today" is another day: what was due today is overdue now.
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        session.refreshTaskCounts(now: nextDay)
        #expect(await eventually { session.taskCounts.overdue >= 2 })
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 2, inProgress: 0, upcoming: 0, byArea: 3))
    }

    @Test func theTagsOfTasksAreReadOnlyWhileAPanelShowsThem() async throws {
        let folder = try TempFolder()
        let tomorrow = try #require(TaskDate(Date(), in: .current)?.adding(days: 1))
        try folder.write("Tasks.md", "- [ ] one @\(tomorrow) #home\n- [ ] two #home #work\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.upcoming == 1 })
        await session.waitForIndex()
        // The counts are there and the tags are not: nobody looks at them.
        #expect(session.taskTags.isEmpty)
        session.taskTagsDidAppear()
        let first = [TaskTagCount(name: "home", count: 2), TaskTagCount(name: "work", count: 1)]
        #expect(await eventually { session.taskTags == first })
        // A panel that closes stops the reading: a change of the index changes the counts and not the tags.
        session.taskTagsDidDisappear()
        try folder.write("More.md", "- [ ] three @\(tomorrow) #new\n")
        #expect(await eventually { session.taskCounts.upcoming == 2 })
        await session.waitForIndex()
        #expect(session.taskTags == first)
        // It opens again and the tags are read at once.
        session.taskTagsDidAppear()
        #expect(
            await eventually {
                session.taskTags
                    == [
                        TaskTagCount(name: "home", count: 2), TaskTagCount(name: "new", count: 1),
                        TaskTagCount(name: "work", count: 1),
                    ]
            })
    }

    @Test func theTagsAreReadWhileAnyOfSeveralPanelsStaysOpen() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one #home\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.taskTagsDidAppear()
        session.taskTagsDidAppear()
        #expect(await eventually { session.taskTags == [TaskTagCount(name: "home", count: 1)] })
        // One of them goes, the other still shows the tags; a stray extra "disappeared" does not go below zero.
        session.taskTagsDidDisappear()
        #expect(session.enrichmentJob.taskTagsShown)
        session.taskTagsDidDisappear()
        session.taskTagsDidDisappear()
        #expect(!session.enrichmentJob.taskTagsShown)
        session.taskTagsDidAppear()
        #expect(session.enrichmentJob.taskTagsShown)
    }

    @Test func aDayChangeTellsTheViews() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let before = session.dayRevision
        session.dayNotifications.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await eventually { session.dayRevision != before })
        #expect(session.dayRevision == before + 1)
    }

    @Test func theSessionWatchesTheDayWhileItRuns() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        #expect(session.dayObservers.count == VaultSession.dayChangeNotifications.count)
        session.stop()
        #expect(session.dayObservers.isEmpty)
    }
}
