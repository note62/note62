import Foundation
import TasksKit
import Testing

@testable import ViewsKit

@Suite struct KanbanTests {
    private func board(_ block: String, _ env: TestVault) async throws -> KanbanBoard {
        let engine = try await env.engine()
        guard case .kanban(let board) = try await engine.evaluate(try parseDefinition(block)) else {
            Issue.record("not a kanban")
            throw ViewEditError.unknownLane("")
        }
        return board
    }

    private func titles(_ lane: KanbanLane) -> [String] { lane.cards.map(\.title) }

    // MARK: Notes

    private let projects = "type: kanban\nsource: folder:Projects\nby: status\nlanes: [idea, active, done]\nwip: 2"

    @Test func lanesOfNotesByAProperty() async throws {
        let board = try await board(projects, TestVault())
        #expect(board.lanes.map(\.id) == ["idea", "active", "done", nil])
        #expect(titles(board.lanes[0]) == ["Kolo", "Starý nápad"])  // by due date, then by title
        #expect(titles(board.lanes[1]) == ["Zahrada", "Web", "Text v uvozovkách"])  // due, then priority
        #expect(titles(board.lanes[2]) == ["Střecha"])
        #expect(titles(board.lanes[3]) == ["Bez stavu"])  // no `status` at all
        #expect(board.lanes.map(\.isOverLimit) == [false, true, false, false])
        #expect(board.cardCount == 7)
        let garden = board.lanes[1].cards[0]
        #expect(
            garden.due == ViewDate(day: day(2026, 12, 20)) && garden.priority == .medium
                && garden.tags == ["dům", "zahrada"])
        #expect(garden.id == "Projects/Zahrada.md" && garden.line == nil)
    }

    @Test func valuesNotInTheLanesGetTheirOwnLane() async throws {
        let board = try await board("type: kanban\nsource: folder:Projects\nby: status\nlanes: [active]", TestVault())
        #expect(board.lanes.map(\.id) == ["active", "done", "idea", nil])
        #expect(board.lanes[0].cards.count == 3)
        let none = try await self.board("type: kanban\nsource: folder:Projects\nby: area", TestVault())
        #expect(none.lanes.map(\.id) == ["dům", "práce", "sport", nil])  // the lanes are the values found
        #expect(none.lanes[0].cards.count == 3)
    }

    @Test func filterSortAndLimitApplyToCards() async throws {
        let sorted = try await board(
            "type: kanban\nsource: folder:Projects\nby: status\nfilter: status != done\nsort: title desc\nlimit: 3",
            TestVault())
        #expect(sorted.cardCount == 3)
        #expect(sorted.lanes.flatMap { $0.cards.map(\.title) } == ["Zahrada", "Web", "Text v uvozovkách"])
    }

    @Test func movingANoteCardChangesTheValueInTheFrontmatter() async throws {
        let env = try TestVault()
        let board = try await board(projects, env)
        let before = try env.read("Projects/Kolo.md")
        let edit = try board.edit(movingCard: "Projects/Kolo.md", toLane: "active")
        #expect(
            edit
                == .setProperty(
                    notePath: "Projects/Kolo.md", key: "status", value: .text("active"), expected: .value(.text("idea"))
                ))
        try ViewEditor(vault: env.vault).apply(edit)
        #expect(
            try env.read("Projects/Kolo.md") == before.replacingOccurrences(of: "status: idea", with: "status: active"))
        // The note shows up in the other lane after the index follows.
        let (index, indexer) = try await env.indexed()
        _ = try await indexer.sync()
        let after = try await ViewEngine(index: index, context: testContext).evaluate(try parseDefinition(projects))
        guard case .kanban(let moved) = after else {
            Issue.record("not a kanban")
            return
        }
        #expect(titles(moved.lanes[0]) == ["Starý nápad"] && titles(moved.lanes[1]).contains("Kolo"))
    }

    @Test func movingToTheLaneWithoutAValueRemovesTheKey() async throws {
        let env = try TestVault()
        let board = try await board(projects, env)
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: "Projects/Web.md", toLane: nil))
        let text = try env.read("Projects/Web.md")
        #expect(!text.contains("status:"))
        #expect(text.contains("area: práce"))
        // And a note without a status gets the key.
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: "Projects/Bez stavu.md", toLane: "idea"))
        #expect(try env.read("Projects/Bez stavu.md").contains("status: idea\n"))
    }

    @Test func movingANoteWithoutFrontmatterCreatesIt() async throws {
        let env = try TestVault()
        let board = try await board("type: kanban\nsource: folder:Notes\nby: status\nlanes: [idea]", env)
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: "Notes/Bez frontmatteru.md", toLane: "idea"))
        #expect(try env.read("Notes/Bez frontmatteru.md").hasPrefix("---\nstatus: idea\n---\n# Bez frontmatteru\n"))
    }

    @Test func aMoveMadeOnStaleDataIsRefused() async throws {
        let env = try TestVault()
        let board = try await board(projects, env)
        let edit = try board.edit(movingCard: "Projects/Kolo.md", toLane: "done")
        try env.write(
            "Projects/Kolo.md",
            try env.read("Projects/Kolo.md").replacingOccurrences(of: "status: idea", with: "status: active"))
        #expect(throws: ViewEditError.stale("status")) { try ViewEditor(vault: env.vault).apply(edit) }
        #expect(try env.read("Projects/Kolo.md").contains("status: active"))
    }

    @Test func movesToUnknownThingsAreRefused() async throws {
        let board = try await board(projects, TestVault())
        #expect(throws: ViewEditError.unknownCard("nope.md")) { try board.edit(movingCard: "nope.md", toLane: "idea") }
        #expect(throws: ViewEditError.unknownLane("maybe")) {
            try board.edit(movingCard: "Projects/Kolo.md", toLane: "maybe")
        }
    }

    @Test func aLaneOfTheDestinationBoardIsValidatedAgainstThatBoard() async throws {
        let board = try await board(projects, TestVault())
        let edit = try board.edit(
            movingCard: "Projects/Kolo.md", toLane: "review", destinationLaneIDs: ["review", nil])
        #expect(
            edit
                == .setProperty(
                    notePath: "Projects/Kolo.md", key: "status", value: .text("review"), expected: .value(.text("idea"))
                ))
        #expect(throws: ViewEditError.unknownLane("active")) {
            try board.edit(movingCard: "Projects/Kolo.md", toLane: "active", destinationLaneIDs: ["review"])
        }
    }

    @Test func numericLanesAreWrittenAsNumbers() throws {
        let text = "---\nrank: 1\n---\n"
        let notes = [
            ViewNote(path: "a.md", title: "a", properties: ["rank": .number(1)]),
            ViewNote(path: "b.md", title: "b", properties: ["rank": .number(2)]),
        ]
        let definition = try parseDefinition("type: kanban\nby: rank")
        let board = definition.evaluateKanban(notes: notes, context: testContext)
        #expect(board.lanes.map(\.id) == ["1", "2"])
        let edit = try board.edit(movingCard: "a.md", toLane: "2")
        #expect(try ViewEditor.apply(edit, to: text) == "---\nrank: 2\n---\n")
    }

    // MARK: Tasks

    @Test func lanesOfTasksByState() async throws {
        let board = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", TestVault())
        #expect(board.lanes.map(\.id) == ["open", "in-progress", "done"])
        #expect(
            titles(board.lanes[0]) == [
                "Vynést bioodpad", "Objednat dlaždice", "Koupit semínka", "Dvakrát stejný řádek",
                "Dvakrát stejný řádek",
                "Bez termínu a bez tagu", "Bez termínu s tagem",
            ])
        #expect(titles(board.lanes[1]) == ["Postavit záhon"])
        #expect(titles(board.lanes[2]) == ["Odeslat fakturu"])
        let first = board.lanes[0].cards[2]
        #expect(
            first.priority == .medium && first.due == ViewDate(day: day(2026, 12, 11)) && first.tags == ["k-udělání"])
        #expect(first.line == 9 && first.taskState == .open && first.notePath == "Tasks/Plan.md")
        let cancelled = try await self.board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nlanes: [cancelled]", TestVault())
        #expect(cancelled.lanes.map(\.id) == ["cancelled"] && titles(cancelled.lanes[0]) == ["Zrušený úkol"])
    }

    @Test func postponedLaneShowsOnlyWhenAskedFor() async throws {
        let env = try TestVault()
        try env.write("Tasks/Later.md", "- [~] Odložený úkol @2026-12-20\n")
        let defaults = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", env)
        #expect(defaults.lanes.map(\.id) == ["open", "in-progress", "done"])
        #expect(!defaults.lanes.flatMap(titles).contains("Odložený úkol"))
        let asked = try await board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nlanes: [postponed]", env)
        #expect(asked.lanes.map(\.id) == ["postponed"] && titles(asked.lanes[0]) == ["Odložený úkol"])
        #expect(asked.lanes[0].cards.first?.taskState == .postponed)
        // the filter knows the state too
        let filtered = try await board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nlanes: [open, postponed]\n"
                + "filter: state = postponed", env)
        #expect(filtered.lanes.map { titles($0) } == [[], ["Odložený úkol"]])
    }

    @Test func lanesOfTasksByTag() async throws {
        let board = try await board(
            "type: kanban\nitems: tasks\nby: tag\nlanes: [k-udělání, čeká, hotovo]\nsource: folder:Tasks", TestVault())
        #expect(board.lanes.map(\.id) == ["k-udělání", "čeká", "hotovo"])
        #expect(titles(board.lanes[0]) == ["Objednat dlaždice", "Koupit semínka"])
        #expect(titles(board.lanes[1]) == ["Postavit záhon", "Bez termínu s tagem"])
        #expect(titles(board.lanes[2]) == ["Odeslat fakturu"])
        #expect(board.cardCount == 5)  // tasks without a lane tag are not on the board
    }

    @Test func tasksAreFilteredByTheirOwnFields() async throws {
        let board = try await board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nfilter: priority >= 2 or due is empty", TestVault())
        // `or` is not supported: the whole text is the value of the first condition and matches nothing.
        #expect(board.cardCount == 0)
        let high = try await self.board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nfilter: priority >= 2", TestVault())
        #expect(high.lanes.flatMap { titles($0) } == ["Koupit semínka"])
        let waiting = try await self.board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nfilter: tags = čeká and due is empty", TestVault())
        #expect(waiting.lanes.flatMap { titles($0) } == ["Bez termínu s tagem"])
        let limited = try await self.board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nsort: text\nlimit: 2", TestVault())
        #expect(limited.cardCount == 2)
    }

    @Test func movingATaskCardChangesItsState() async throws {
        let env = try TestVault()
        let board = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", env)
        let original = try env.read("Tasks/Plan.md")
        let card = try #require(board.lanes[0].cards.first { $0.title == "Koupit semínka" })
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: card.id, toLane: "done"))
        let after = try env.read("Tasks/Plan.md")
        let old = TextLines.split(original).map(\.content)
        let new = TextLines.split(after).map(\.content)
        #expect(new.count == old.count)
        #expect(
            new[9].hasPrefix("- [x] Koupit semínka @2026-12-11 !! #k-udělání") && new[9].contains("done:2026-12-10"))
        #expect(zip(old, new).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset) == [9])
    }

    @Test func movingARecurringTaskCardCompletesIt() async throws {
        let env = try TestVault()
        let board = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", env)
        let card = try #require(board.lanes[0].cards.first { $0.title == "Vynést bioodpad" })
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: card.id, toLane: "done"))
        let lines = TextLines.split(try env.read("Tasks/Plan.md")).map(\.content)
        #expect(lines[13] == "- [ ] Vynést bioodpad @2026-12-17 every week")
        #expect(lines[14] == "- [x] Vynést bioodpad @2026-12-10 every week done:2026-12-10")
    }

    @Test func movingATaskCardBetweenTagLanes() async throws {
        let env = try TestVault()
        let block = "type: kanban\nitems: tasks\nby: tag\nlanes: [k-udělání, čeká, hotovo]\nsource: folder:Tasks"
        let board = try await board(block, env)
        let card = try #require(board.lanes[0].cards.first { $0.title == "Objednat dlaždice" })
        try ViewEditor(vault: env.vault).apply(try board.edit(movingCard: card.id, toLane: "hotovo"))
        #expect(
            TextLines.split(try env.read("Tasks/Plan.md"))[11].content
                == "- [ ] Objednat dlaždice @2026-12-10 18:00 #hotovo ^dlazdice")
        // The card keeps its identity (the block ID), so the identity of the task survives the move.
        let (index, _) = try await env.indexed()
        #expect(try await index.task(id: card.id)?.task.tags == ["hotovo"])
    }

    @Test func aTaskMovedMeanwhileIsRefusedOrFound() async throws {
        let env = try TestVault()
        let board = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", env)
        let card = try #require(board.lanes[0].cards.first { $0.title == "Koupit semínka" })
        let edit = try board.edit(movingCard: card.id, toLane: "in-progress")
        try env.write("Tasks/Plan.md", "Řádek navíc\n" + (try env.read("Tasks/Plan.md")))
        try ViewEditor(vault: env.vault).apply(edit)
        let lines = TextLines.split(try env.read("Tasks/Plan.md")).map(\.content)
        #expect(lines[10].hasPrefix("- [@] Koupit semínka"))
        let stale = try board.edit(movingCard: card.id, toLane: "done")
        try env.write(
            "Tasks/Plan.md",
            try env.read("Tasks/Plan.md").replacingOccurrences(of: "Koupit semínka", with: "Koupit něco"))
        #expect(throws: ViewEditError.self) { try ViewEditor(vault: env.vault).apply(stale) }
    }

    // MARK: Priorities that are not 1...3

    @Test func aPriorityOutsideTheRangeIsIgnoredAndNeverTraps() throws {
        let notes = [
            ViewNote(path: "a.md", title: "A", properties: ["status": .text("x"), "priority": .number(1e300)]),
            ViewNote(path: "b.md", title: "B", properties: ["status": .text("x"), "priority": .number(2.5)]),
            ViewNote(path: "c.md", title: "C", properties: ["status": .text("x"), "priority": .number(-4)]),
            ViewNote(path: "d.md", title: "D", properties: ["status": .text("x"), "priority": .number(3)]),
            ViewNote(path: "e.md", title: "E", properties: ["status": .text("x"), "priority": .number(.infinity)]),
        ]
        let definition = try parseDefinition("type: kanban\nby: status")
        let board = definition.evaluateKanban(notes: notes, context: testContext)
        let cards = board.lanes.flatMap(\.cards)
        #expect(cards.map(\.title) == ["D", "A", "B", "C", "E"])  // `3` first, the rest by title
        #expect(cards.map(\.priority) == [.high, nil, nil, nil, nil])
    }

    @Test func tasksOutsideTheDisplayedLanesDoNotUseUpTheLimit() async throws {
        // `Vynést bioodpad` and others come first by due date but have no `#čeká`.
        let tagged = try await board(
            "type: kanban\nitems: tasks\nby: tag\nlanes: [čeká]\nsource: folder:Tasks\nlimit: 1", TestVault())
        #expect(tagged.cardCount == 1)
        // The cancelled task is not shown with the default lanes, so it must not take the place of a card.
        let state = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks\nlimit: 100", TestVault())
        let all = try await board("type: kanban\nitems: tasks\nsource: folder:Tasks", TestVault())
        #expect(state.cardCount == all.cardCount)
        let doneOnly = try await board(
            "type: kanban\nitems: tasks\nsource: folder:Tasks\nlanes: [done]\nlimit: 1", TestVault())
        #expect(titles(doneOnly.lanes[0]) == ["Odeslat fakturu"])
    }

    @Test func aLaneThatIsNotACanonicalNumberStaysText() throws {
        let notes = [
            ViewNote(path: "a.md", title: "a", properties: ["code": .text("x")]),
            ViewNote(path: "b.md", title: "b", properties: ["code": .text("007")]),
        ]
        let board = try parseDefinition("type: kanban\nby: code").evaluateKanban(notes: notes, context: testContext)
        guard case .setProperty(_, _, let value, _) = try board.edit(movingCard: "a.md", toLane: "007") else {
            Issue.record("not a property edit")
            return
        }
        #expect(value == .text("007"))
    }

    @Test func movingKeepsTheTypeOfTheValue() throws {
        func moved(_ value: ViewValue, to lane: String, lanes: String = "") throws -> ViewValue? {
            let notes = [ViewNote(path: "a.md", title: "a", properties: ["p": value])]
            let board = try parseDefinition("type: kanban\nby: p\n\(lanes)")
                .evaluateKanban(notes: notes, context: testContext)
            guard case .setProperty(_, _, let new, _) = try board.edit(movingCard: "a.md", toLane: lane) else {
                Issue.record("not a property edit")
                return nil
            }
            return new
        }
        #expect(try moved(.bool(true), to: "false", lanes: "lanes: [true, false]") == .bool(false))
        #expect(try moved(.number(2.5), to: "3.5", lanes: "lanes: [2.5, 3.5]") == .number(3.5))
        #expect(try moved(.link("Web"), to: "Docs", lanes: "lanes: [Web, Docs]") == .link("Docs"))
        #expect(try moved(.text("x"), to: "7", lanes: "lanes: [x, 7]") == .text("7"))
        #expect(try moved(.number(1), to: "2", lanes: "lanes: [1, 2]") == .number(2))
        // The most negative Int is no number to write (and no crash).
        #expect(
            try moved(.text("x"), to: "-9223372036854775808", lanes: "lanes: [x, -9223372036854775808]")
                == .text("-9223372036854775808"))
        #expect(
            try moved(.number(1), to: "-9223372036854775808", lanes: "lanes: [1, -9223372036854775808]")
                == .text("-9223372036854775808"))
    }
}
