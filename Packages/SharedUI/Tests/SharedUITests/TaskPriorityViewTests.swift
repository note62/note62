import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The view of tasks by priority (docs/07, "Pohledy"): the open and in-progress tasks that have a priority, in a
/// group for each priority.
@MainActor
@Suite struct TaskPriorityViewTests {
    private func day(_ offset: Int) throws -> TaskDate {
        try #require(TaskDate(Date(), in: .current)?.adding(days: offset))
    }

    private func loaded(_ model: TaskViewModel, until condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            await model.reload()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private func texts(_ section: TaskViewSection) -> [String] { section.rows.map(\.task.text) }

    /// The session of the notes of `folder`, which the caller keeps alive for as long as it uses the session.
    private func makeSession(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write(
            "B.md",
            """
            - [ ] high late @\(try day(2)) !!!
            - [ ] medium !!
            """)
        try folder.write(
            "A.md",
            """
            - [@] high working !!!
            - [ ] high soon @\(try day(1)) !!!
            - [ ] low !
            - [ ] without priority
            - [@] without priority either @\(try day(1))
            - [x] done with priority !!! done:\(try day(0))
            - [-] cancelled with priority !!
            """)
        return try await makeIndexedSession(folder)
    }

    @Test func holdsOnlyOpenTasksWithAPriorityGroupedHighFirstAndSorted() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .byPriority)
        #expect(model.grouping == nil)
        let done = await loaded(model) { model.count == 5 }
        #expect(done)
        #expect(model.sections.map(\.kind) == [.priority(.high), .priority(.medium), .priority(.low)])
        // By due date (none last), then by path and line.
        #expect(texts(model.sections[0]) == ["high soon", "high late", "high working"])
        #expect(texts(model.sections[1]) == ["medium"])
        #expect(texts(model.sections[2]) == ["low"])
        let all = model.sections.flatMap(\.rows)
        #expect(all.allSatisfy { $0.task.priority != nil && ($0.task.state == .open || $0.task.state == .inProgress) })
    }

    @Test func anEmptyGroupIsNotShown() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] low !\n- [ ] high !!!\n- [ ] none\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .byPriority)
        let done = await loaded(model) { model.count == 2 }
        #expect(done)
        #expect(model.sections.map(\.kind) == [.priority(.high), .priority(.low)])
    }

    @Test func theSidebarCountIsTheNumberOfRowsOfTheView() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byPriority == 5 })
        let model = TaskViewModel(session: session, kind: .byPriority)
        await model.reload()
        #expect(model.count == session.taskCounts.byPriority)
        #expect(model.headerCount == session.taskCounts.byPriority)
    }

    @Test func aChangedPriorityMovesTheTaskAndARemovedOneLeavesTheView() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .byPriority)
        let done = await loaded(model) { model.count == 5 }
        #expect(done)
        let low = try #require(model.sections.last?.rows.first)
        model.setPriority(.high, of: low)
        #expect(model.failure == nil)
        let moved = await loaded(model) { model.sections.first?.rows.count == 4 }
        #expect(moved)
        #expect(model.sections.map(\.kind) == [.priority(.high), .priority(.medium)])
        let medium = try #require(model.sections.last?.rows.first)
        model.setPriority(nil, of: medium)
        let removed = await loaded(model) { model.count == 4 }
        #expect(removed)
        #expect(model.sections.map(\.kind) == [.priority(.high)])
    }

    @Test func titlesOfTheGroupsAndOfTheView() {
        func title(_ priority: TaskPriority) -> String {
            TaskViewSection(kind: .priority(priority), rows: []).title(grouping: nil, dayText: { _ in "" })
        }
        #expect(title(.high) == String(localized: "High Priority"))
        #expect(Set([title(.high), title(.medium), title(.low)]).count == 3)
        #expect(TaskViewTitle.symbol(.byPriority) == .priority)
    }

    @Test func theTodayViewHasItsOwnIconNotTheOneOfFavorites() {
        #expect(TaskViewTitle.symbol(.today) == .sunrise)
        #expect(TaskViewTitle.symbol(.today) != .favorite)
    }
}
