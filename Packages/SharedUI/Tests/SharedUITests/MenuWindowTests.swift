import Foundation
import TasksKit
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

@Suite struct MenuWindowRulesTests {
    private let all = Set(MenuWindow.Part.allCases)

    @Test func everyPartIsOnUntilItIsTurnedOff() throws {
        let defaults = TestDefaults()
        defer { defaults.cleanup() }
        #expect(MenuWindow.enabledParts(defaults.defaults) == all)
        defaults.defaults.set(false, forKey: MenuWindow.Part.note.storageKey)
        defaults.defaults.set(true, forKey: MenuWindow.Part.tasks.storageKey)
        #expect(MenuWindow.enabledParts(defaults.defaults) == all.subtracting([.note]))
    }

    @Test func theCaretWithEveryPartOn() {
        let expected: [(MenuWindow.Trigger, MenuWindow.Focus)] = [
            (.click, .note), (.quickNoteShortcut, .note), (.newTaskShortcut, .newTask), (.searchShortcut, .search),
        ]
        for (trigger, focus) in expected {
            let layout = MenuWindow.layout(for: trigger, enabled: all)
            #expect(layout.focus == focus, "\(trigger)")
            #expect(layout.parts == all)
            #expect(!layout.isAlone)
            #expect(layout.closesAfterAdding == (trigger == .newTaskShortcut))
        }
    }

    @Test func aClickWithoutTheNoteGoesToTheSearchOrNowhere() {
        #expect(MenuWindow.layout(for: .click, enabled: all.subtracting([.note])).focus == .search)
        let without = all.subtracting([.note, .search])
        let layout = MenuWindow.layout(for: .click, enabled: without)
        #expect(layout.focus == nil)
        #expect(layout.parts == without)
    }

    @Test func theShortcutOfAPartTurnedOffShowsOnlyThatPart() {
        check(.quickNoteShortcut, .note, .note)
        check(.newTaskShortcut, .tasks, .newTask)
        check(.searchShortcut, .search, .search)
    }

    private func check(_ trigger: MenuWindow.Trigger, _ part: MenuWindow.Part, _ focus: MenuWindow.Focus) {
        let enabled = all.subtracting([part])
        let layout = MenuWindow.layout(for: trigger, enabled: enabled)
        #expect(layout.parts == [part], "\(trigger)")
        #expect(layout.isAlone)
        #expect(layout.focus == focus)
        // The next click shows the usual window.
        #expect(MenuWindow.layout(for: .click, enabled: enabled).parts == enabled)
    }

    @Test func aShortcutMovesTheCaretInAnOpenWindow() {
        let all = Set(MenuWindow.Part.allCases)
        let open = MenuWindow.layout(for: .click, enabled: all)
        func step(_ trigger: MenuWindow.Trigger, _ caretInNote: Bool = false) -> MenuWindow.Step {
            MenuWindow.step(for: trigger, open: open, caretIsInNote: caretInNote)
        }
        #expect(MenuWindow.step(for: .searchShortcut, open: nil, caretIsInNote: false) == .show)
        #expect(step(.searchShortcut, true) == .moveCaret(.search))
        #expect(step(.newTaskShortcut) == .moveCaret(.newTask))
        #expect(step(.quickNoteShortcut) == .moveCaret(.note))
        // Pressed with the caret already in the note, it closes the window as before; a click always does.
        #expect(step(.quickNoteShortcut, true) == .close)
        #expect(step(.click) == .close)
    }

    @Test(arguments: [MenuWindow.Trigger.quickNoteShortcut, .newTaskShortcut, .searchShortcut])
    func aShortcutOfAPartThatIsNotThereShowsItsWindow(trigger: MenuWindow.Trigger) {
        let open = MenuWindow.layout(for: .click, enabled: [.favorites])
        #expect(MenuWindow.step(for: trigger, open: open, caretIsInNote: false) == .replace)
    }

    @Test func theHeaderTellsTheStateOfTheSynchronization() {
        let failure = SyncFailure(kind: .network, detail: "offline")
        #expect(MenuWindowSyncState(.off) == nil)
        #expect(MenuWindowSyncState(.synced) == .synchronized)
        #expect(MenuWindowSyncState(.syncing) == .synchronizing)
        #expect(MenuWindowSyncState(.error, failure: failure) == .failed(failure))
        #expect(MenuWindowSyncState(.conflicts, conflicts: 2) == .conflicts(2))
        #expect(MenuWindowSyncState(.incomplete) == .incomplete)
    }
}

/// The views of the window are in the app target, so what they show is checked in their sources (#1332).
@Suite struct MenuWindowViewSourceTests {
    private func appSource(_ file: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent("Apps/Note62-macOS/" + file), encoding: .utf8)
    }

    @Test func theIconOfTasksOpensTodayBesideTheCount() throws {
        let tasks = try appSource("MenuWindowTasks.swift")
        #expect(tasks.contains(#"AppIconButton(.tasks, label: "Show Today’s Tasks")"#))
        #expect(tasks.contains("actions.showTodayTasks(session)"))
        #expect(!tasks.contains("more in the app"))
        let controller = try appSource("MenuBarController.swift")
        #expect(controller.contains("$0.showTaskView(.today)"))
    }

    @Test func theHintOfTheClickedWindowIsGone() throws {
        let field = try appSource("QuickTaskView.swift")
        #expect(!field.contains("you can type another"))
        #expect(field.contains("overlay(alignment: .leading) { confirmationLine }"))
    }

    @Test(arguments: ["MenuWindowView.swift", "MenuWindowTasks.swift", "MenuWindowSearch.swift"])
    func theHeadingsUseTheirToken(file: String) throws {
        #expect(try appSource(file).contains("chrome.menuWindowHeading"))
    }
}

extension TempFolder {
    fileprivate func setModified(_ path: String, _ date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date], ofItemAtPath: url.appendingPathComponent(path).path)
    }
}

@MainActor
@Suite struct MenuWindowListsTests {
    @Test func theRecentNotesAreTheFourEditedLast() async throws {
        let folder = try TempFolder()
        for number in 1...6 {
            try folder.write("Note \(number).md", "text")
            try folder.setModified("Note \(number).md", Date(timeIntervalSince1970: Double(1_000 * number)))
        }
        try folder.write("Secret.md.n62lock", "N62LOCK 1\nsecret")
        try folder.setModified("Secret.md.n62lock", Date(timeIntervalSince1970: 10_000))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // Opening does not count.
        session.open("Note 1.md")

        let rows = try #require(await session.recentlyEditedNotes())
        let recents = session.menuWindowRecents(rows)
        #expect(recents.map(\.name) == ["Secret", "Note 6", "Note 5", "Note 4"])
        #expect(recents.map(\.isLocked) == [true, false, false, false])
        #expect(session.menuWindowSyncState == nil)
    }

    @Test func theFavoritesAreTheFirstFourInEveryOrderOfTheSidebar() async throws {
        let folder = try TempFolder()
        let names = ["F", "B", "E", "A", "D", "C"]
        for (offset, name) in names.enumerated() {
            try folder.write("\(name).md", "text")
            try folder.setModified("\(name).md", Date(timeIntervalSince1970: Double(1_000 * (offset + 1))))
        }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        await session.refreshFavorites()
        for name in names { session.setFavorite("\(name).md", true) }
        let defaults = TestDefaults()
        defer { defaults.cleanup() }

        func shown(_ order: FavoriteOrder?) async -> [String] {
            if let order { defaults.defaults.set(order.rawValue, forKey: VaultSession.favoritesSortKey) }
            return await session.menuWindowFavorites(defaults: defaults.defaults).map(\.name)
        }
        #expect(await shown(nil) == ["F", "B", "E", "A"])
        #expect(await shown(.name) == ["A", "B", "C", "D"])
        #expect(await shown(.modified) == ["C", "D", "A", "E"])
        #expect(await shown(.custom) == ["F", "B", "E", "A"])
        // A changed order alone makes the window read the list again.
        #expect(session.menuWindowFavoritesKey(sort: "name") != session.menuWindowFavoritesKey(sort: "custom"))
    }

    @Test func eachHeadingOpensItsSectionOfTheSidebar() {
        #expect(MenuWindow.ListSection.allCases.map(\.rawValue) == ["favorites", "recent"])
    }
}

@MainActor
@Suite struct MenuWindowTasksTests {
    private static func day(_ offset: Int) throws -> TaskDate {
        let today = try #require(TaskDate(Date(), in: .current))
        return try #require(today.adding(days: offset))
    }

    private static func texts(_ model: MenuWindowTasksModel) -> [String] { model.list.rows.map(\.task.text) }

    /// Reads the list until the index shows the change (`condition`).
    private static func settle(_ model: MenuWindowTasksModel, until condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            await model.reload()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func overdueThenTodayThenCompletedToday() async throws {
        let folder = try TempFolder()
        let today = try Self.day(0)
        try folder.write(
            "Tasks.md",
            """
            - [ ] today @\(today)
            - [ ] late @\(try Self.day(-1))
            - [ ] later @\(try Self.day(1))
            - [ ] no date
            - [x] done today @\(try Self.day(5)) done:\(today)
            - [x] done yesterday @\(today) done:\(try Self.day(-1))
            - [x] done without a date @\(today)
            - [-] cancelled @\(today)
            - [@] started @\(today)
            """)
        try folder.write("Secret.md.n62lock", "N62LOCK 1\nsecret")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowTasksModel(session: session)
        await model.reload()

        #expect(Self.texts(model) == ["late", "today", "started", "done today"])
        #expect(model.list.doneCount == 1)
        #expect(model.list.totalCount == 4)
        #expect(model.isLoaded)
    }

    /// The rows under Today and the found ones show the labels of links, and a label opens what it points to (#1743).
    @Test func theLinksOfARowAreTheirLabelsAndOpen() async throws {
        let folder = try TempFolder()
        let text = "Pay the bill – [mail](https://mail.example.com/u/0/42) by [[Garden plan|the plan]] or [[Nobody]]"
        try folder.write("Home/Tasks.md", "- [ ] \(text) @\(try Self.day(0))\n")
        try folder.write("Garden plan.md", "# Garden plan\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let tasks = MenuWindowTasksModel(session: session)
        await tasks.reload()
        let row = try #require(tasks.list.rows.first)
        let parts = session.textParts(of: row)
        #expect(parts.spokenText == "Pay the bill – mail by the plan or Nobody")
        #expect(parts.linkIndices.map { parts[$0].text } == ["mail", "the plan"])

        let search = MenuWindowSearchModel(session: session, debounce: .zero)
        search.query = "bill"
        await search.settle()
        #expect(search.textParts(of: try #require(search.tasks.first)) == parts)

        session.openTask(row, link: try #require(parts.compactMap(\.link).first))
        #expect(session.openNotePath == "Garden plan.md")
        session.openTask(row)
        #expect(session.openNotePath == "Home/Tasks.md")
    }

    @Test func atMostFiveRowsAndTheCountOfAll() async throws {
        let folder = try TempFolder()
        let today = try Self.day(0)
        let open = (1...11).map { "- [ ] open \($0) @\(today)" }
        let done = (1...2).map { "- [x] done \($0) done:\(today)" }
        try folder.write("Tasks.md", (open + done).joined(separator: "\n"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowTasksModel(session: session)
        await model.reload()

        #expect(model.list.rows.map(\.task.text) == (1...5).map { "open \($0)" })
        #expect(model.list.doneCount == 2)
        #expect(model.list.totalCount == 13)
    }

    @Test func aClickMovesTheTaskAtOnceAndWritesTheNote() async throws {
        let folder = try TempFolder()
        let today = try Self.day(0)
        try folder.write("Tasks.md", "- [ ] first @\(today)\n- [ ] second @\(today)\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowTasksModel(session: session)
        await model.reload()

        model.toggle(try #require(model.list.rows.first))
        #expect(Self.texts(model) == ["second", "first"])
        #expect(model.list.doneCount == 1)
        #expect(model.failure == nil)
        // Read again at once: the index may still report the task as open.
        await model.reload()
        #expect(model.list.doneCount == 1)
        #expect(await Self.settle(model) { model.list.rows.last?.task.completedOn == today })

        model.toggle(try #require(model.list.rows.last))
        #expect(model.list.doneCount == 0)
        let file = folder.url.appendingPathComponent("Tasks.md")
        #expect(await eventually { (try? String(contentsOf: file, encoding: .utf8))?.contains("done:") == false })
        #expect(await Self.settle(model) { Self.texts(model) == ["first", "second"] })
    }

    @Test func aRepeatingTaskShowsAsCompletedOnceTheIndexHasIt() async throws {
        let folder = try TempFolder()
        let today = try Self.day(0)
        try folder.write("Tasks.md", "- [ ] water @\(today) every day\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowTasksModel(session: session)
        await model.reload()

        model.toggle(try #require(model.list.rows.first))
        #expect(await Self.settle(model) { model.list.doneCount == 1 && model.list.totalCount == 1 })
    }

    @Test func theSearchFindsOpenTasksOfAnyDate() async throws {
        let folder = try TempFolder()
        try folder.write(
            "Home/Tasks.md",
            """
            - [ ] Order filter #house
            - [ ] order flowers @\(try Self.day(30))
            - [x] order done done:\(try Self.day(0))
            - [~] order postponed
            - [ ] Čerpadlo
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowSearchModel(session: session, debounce: .zero)
        func search(_ query: String) async -> [String] {
            model.query = query
            await model.settle()
            return model.tasks.map(\.task.text).sorted()
        }

        #expect(await search("ORDER") == ["Order filter", "order flowers"])
        #expect(model.isSearching)
        #expect(await search("cerpadlo") == ["Čerpadlo"])
        #expect(await search("order tag:house") == ["Order filter"])
        #expect(await search("order path:Work") == [])
        #expect(await search("  ") == [])
        #expect(!model.isSearching)
    }

    @Test func theSelectionGoesThroughTheNotesAndThenTheTasks() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "seeds and soil\n")
        try folder.write("Home/Tasks.md", "- [ ] buy seeds\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowSearchModel(session: session, debounce: .zero)
        #expect(model.selected == nil && !model.foundNothing)
        model.query = "seeds"
        await model.settle()
        // Both notes have the word; the task comes after them.
        #expect(model.hits.count == 3)
        #expect(Set(model.hits.prefix(2).map(\.path)) == ["Garden.md", "Home/Tasks.md"])
        #expect(model.hits.last == model.tasks.first.map(MenuWindowHit.task))
        #expect(model.selected == model.hits.first)
        model.moveSelection(by: -1)
        #expect(model.selected == model.hits.first)
        model.moveSelection(by: 100)
        #expect(model.selected == model.hits.last)
        model.query = "seed"
        #expect(model.selected == model.hits.first)

        model.query = "nowhere"
        await model.settle()
        #expect(model.foundNothing)

        // Esc clears the search first; the second one is for the window.
        #expect(model.clear())
        #expect(!model.isSearching && !model.foundNothing)
        #expect(!model.clear())
    }

    @Test func aBoxOfAFoundTaskChecksIt() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] buy seeds\n- [ ] sow seeds\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowSearchModel(session: session, debounce: .zero)
        model.query = "seeds"
        await model.settle()
        model.toggle(try #require(model.tasks.first { $0.task.text == "buy seeds" }))
        #expect(model.tasks.map(\.task.text) == ["sow seeds"])
        #expect(model.failure == nil)
        let written = try String(contentsOf: folder.url.appendingPathComponent("Tasks.md"), encoding: .utf8)
        #expect(written.contains("- [x] buy seeds"))
        // The index may still say the task is open.
        model.refresh()
        await model.settle()
        #expect(model.tasks.map(\.task.text) == ["sow seeds"])
    }

    /// A checked task is only held back while the index still reports its old line.
    @Test func aCheckedTaskThatIsOpenedAgainComesBack() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] buy seeds\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowSearchModel(session: session, debounce: .zero)
        model.query = "seeds"
        await model.settle()
        model.toggle(try #require(model.tasks.first))
        // The index catches up: it no longer reports the open line.
        #expect(
            await eventuallyQuery {
                model.refresh()
                await model.settle()
                return !model.holdsBack
            })
        try folder.write("Tasks.md", "- [ ] buy seeds\n")
        #expect(
            await eventuallyQuery {
                model.refresh()
                await model.settle()
                return model.tasks.map(\.task.text) == ["buy seeds"]
            })
    }

    /// The note takes the keyboard when it appears; the search takes it back when the person is searching.
    @Test func theSearchKeepsTheKeyboardFromANoteThatAppears() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = MenuWindowSearchModel(session: session, debounce: .zero)
        #expect(!model.keepsKeyboard(openedFor: .note))
        #expect(model.keepsKeyboard(openedFor: .search))
        model.query = "seeds"
        #expect(model.keepsKeyboard(openedFor: .note))
    }

    /// The line of a new task outlives the window: closing it lets the note go, not what is typed.
    @Test func aTypedTaskWaitsForItsVault() {
        let desk = CaptureDeskModel()
        let first = UUID()
        let second = UUID()
        desk.setTaskDraft("buy seeds @2030-01-01", for: first)
        desk.close()
        #expect(desk.taskDraft(for: first) == "buy seeds @2030-01-01")
        #expect(desk.taskDraft(for: second).isEmpty)
        // What was typed while the line was written stays; the line itself goes.
        desk.setTaskDraft("buy seeds @2030-01-01 and soil", for: first)
        desk.taskWasAdded("buy seeds @2030-01-01", for: first)
        #expect(desk.taskDraft(for: first).trimmingCharacters(in: .whitespaces) == "and soil")
        desk.setTaskDraft("", for: first)
        #expect(desk.taskDraft(for: first).isEmpty)
    }
}
