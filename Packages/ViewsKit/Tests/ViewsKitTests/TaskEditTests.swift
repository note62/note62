import Foundation
import TasksKit
import Testing

@testable import ViewsKit

@Suite struct TaskEditTests {
    private let plan: String = {
        (try? String(contentsOf: TestVault.fixture.appendingPathComponent("Tasks/Plan.md"), encoding: .utf8)) ?? ""
    }()

    private func lines(_ text: String) -> [String] { TextLines.split(text).map(\.content) }

    private func source(_ text: String, line: Int) -> String { lines(text)[line] }

    private func edit(_ change: TaskChange, line: Int, in text: String) throws -> String {
        try ViewEditor.apply(
            .updateTask(
                notePath: "Tasks/Plan.md", line: line, expectedSource: source(text, line: line), change: change),
            to: text)
    }

    /// Only the given lines differ (compared as lines of the old text).
    private func expectOnlyChanged(_ old: String, _ new: String, lines changed: [Int]) {
        let a = lines(old)
        let b = lines(new)
        #expect(a.count == b.count)
        for index in a.indices where !changed.contains(index) { #expect(a[index] == b[index], "line \(index)") }
        for index in changed { #expect(a[index] != b[index], "line \(index)") }
    }

    @Test func theFixtureHasTheTasksTheTestsExpect() {
        let tasks = TaskItem.parseAll(in: plan)
        #expect(tasks.count == 10)
        #expect(tasks.first?.lineNumber == 9)
    }

    @Test func changesTheState() throws {
        let done = try edit(.setState(.done, today: referenceToday), line: 9, in: plan)
        expectOnlyChanged(plan, done, lines: [9])
        let task = try #require(TaskItem.parseAll(in: done).first { $0.lineNumber == 9 })
        #expect(task.state == .done && task.completedOn == referenceToday)
        #expect(task.due == TaskDue(date: day(2026, 12, 11)) && task.priority == .medium && task.tags == ["k-udělání"])

        let reopened = try edit(.setState(.open, today: referenceToday), line: 12, in: plan)
        expectOnlyChanged(plan, reopened, lines: [12])
        let again = try #require(TaskItem.parseAll(in: reopened).first { $0.lineNumber == 12 })
        #expect(again.state == .open && again.completedOn == nil)

        let progress = try edit(.setState(.inProgress, today: referenceToday), line: 14, in: plan)
        #expect(lines(progress)[14] == "- [@] Bez termínu a bez tagu")
        // The same state: nothing changes.
        #expect(try edit(.setState(.open, today: referenceToday), line: 14, in: plan) == plan)
    }

    @Test func completingARecurringTaskAddsTheNextOccurrence() throws {
        let result = try edit(.setState(.done, today: referenceToday), line: 13, in: plan)
        let new = lines(result)
        #expect(new.count == lines(plan).count + 1)
        #expect(new[13] == "- [ ] Vynést bioodpad @2026-12-17 every week")
        #expect(new[14] == "- [x] Vynést bioodpad @2026-12-10 every week done:2026-12-10")
        #expect(new[15...] == lines(plan)[14...])
    }

    @Test func changesTheDueDateAndKeepsTheRest() throws {
        let moved = try edit(
            .setDue(TaskDue(date: day(2026, 12, 20), time: TaskTime(hour: 8, minute: 5))), line: 9, in: plan)
        expectOnlyChanged(plan, moved, lines: [9])
        let task = try #require(TaskItem.parseAll(in: moved).first { $0.lineNumber == 9 })
        #expect(task.due == TaskDue(date: day(2026, 12, 20), time: TaskTime(hour: 8, minute: 5)))
        #expect(task.priority == .medium && task.tags == ["k-udělání"] && task.text == "Koupit semínka")

        let dated = try edit(.setDue(TaskDue(date: day(2026, 12, 12))), line: 14, in: plan)
        #expect(lines(dated)[14] == "- [ ] Bez termínu a bez tagu @2026-12-12")
        let cleared = try edit(.setDue(nil), line: 9, in: plan)
        #expect(lines(cleared)[9] == "- [ ] Koupit semínka !! #k-udělání")
        #expect(try edit(.setDue(TaskDue(date: day(2026, 12, 11))), line: 9, in: plan) == plan)
    }

    @Test func changesThePriority() throws {
        let high = try edit(.setPriority(.high), line: 14, in: plan)
        #expect(lines(high)[14] == "- [ ] Bez termínu a bez tagu !!!")
        let none = try edit(.setPriority(nil), line: 9, in: plan)
        #expect(lines(none)[9] == "- [ ] Koupit semínka @2026-12-11 #k-udělání")
    }

    @Test func changesTheRecurrence() throws {
        let weekly = try edit(.setRecurrence(.interval(count: 1, unit: .week)), line: 14, in: plan)
        expectOnlyChanged(plan, weekly, lines: [14])
        #expect(lines(weekly)[14] == "- [ ] Bez termínu a bez tagu every week")
        let daily = try edit(.setRecurrence(.interval(count: 1, unit: .day)), line: 13, in: plan)
        expectOnlyChanged(plan, daily, lines: [13])
        #expect(lines(daily)[13] == "- [ ] Vynést bioodpad @2026-12-10 every day")
        let none = try edit(.setRecurrence(nil), line: 13, in: plan)
        #expect(lines(none)[13] == "- [ ] Vynést bioodpad @2026-12-10")
        let same = try edit(.setRecurrence(.interval(count: 1, unit: .week)), line: 13, in: plan)
        #expect(same == plan)
    }

    /// The date picker of a view writes the due date and the repeat in one edit, the repeat through `setRecurrence`
    /// (replaced, never a second token).
    @Test func changesTheDueDateAndTheRecurrenceTogether() throws {
        let custom = try #require(TaskItem.parse(line: "- [ ] a every 2 weeks on mon,thu")?.recurrence)
        let both = try edit(.setSchedule(due: TaskDue(date: day(2026, 12, 14)), recurrence: custom), line: 13, in: plan)
        expectOnlyChanged(plan, both, lines: [13])
        #expect(lines(both)[13] == "- [ ] Vynést bioodpad @2026-12-14 every 2 weeks on mon,thu")
        let dated = try edit(
            .setSchedule(due: TaskDue(date: day(2026, 12, 12)), recurrence: TaskRecurrence(.workdays)), line: 14,
            in: plan)
        #expect(lines(dated)[14] == "- [ ] Bez termínu a bez tagu @2026-12-12 every weekday")
        let cleared = try edit(.setSchedule(due: nil, recurrence: nil), line: 13, in: plan)
        #expect(lines(cleared)[13] == "- [ ] Vynést bioodpad")
        let same = try edit(
            .setSchedule(due: TaskDue(date: day(2026, 12, 10)), recurrence: .interval(count: 1, unit: .week)),
            line: 13, in: plan)
        #expect(same == plan)
    }

    // MARK: Lane tags

    private let lanes = ["k-udělání", "čeká", "hotovo"]

    @Test func movesATaskToAnotherTagLane() throws {
        let waiting = try edit(.setLaneTag(lanes: lanes, tag: "čeká"), line: 9, in: plan)
        expectOnlyChanged(plan, waiting, lines: [9])
        #expect(lines(waiting)[9] == "- [ ] Koupit semínka @2026-12-11 !! #čeká")
        let task = try #require(TaskItem.parseAll(in: waiting).first { $0.lineNumber == 9 })
        #expect(task.tags == ["čeká"] && task.priority == .medium && task.due == TaskDue(date: day(2026, 12, 11)))
    }

    @Test func aTagIsInsertedBeforeTheBlockID() throws {
        let moved = try edit(.setLaneTag(lanes: lanes, tag: "hotovo"), line: 11, in: plan)
        #expect(lines(moved)[11] == "- [ ] Objednat dlaždice @2026-12-10 18:00 #hotovo ^dlazdice")
        let task = try #require(TaskItem.parseAll(in: moved).first { $0.lineNumber == 11 })
        #expect(task.blockID == "dlazdice" && task.tags == ["hotovo"])
    }

    @Test func addsAndRemovesLaneTags() throws {
        let added = try edit(.setLaneTag(lanes: lanes, tag: "hotovo"), line: 14, in: plan)
        #expect(lines(added)[14] == "- [ ] Bez termínu a bez tagu #hotovo")
        let removed = try edit(.setLaneTag(lanes: lanes, tag: nil), line: 15, in: plan)
        #expect(lines(removed)[15] == "- [ ] Bez termínu s tagem")
        // Already in the lane: nothing changes.
        #expect(try edit(.setLaneTag(lanes: lanes, tag: "čeká"), line: 15, in: plan) == plan)
        // A tag that is not a lane tag stays.
        let other = "- [ ] Úkol #kolo #čeká\n"
        let moved = try ViewEditor.apply(
            .updateTask(
                notePath: "a.md", line: 0, expectedSource: "- [ ] Úkol #kolo #čeká",
                change: .setLaneTag(lanes: lanes, tag: "hotovo")),
            to: other)
        #expect(moved == "- [ ] Úkol #kolo #hotovo\n")
    }

    @Test func aLaneTagInCodeOrACommentIsNotTheTagThatIsRemoved() throws {
        for (text, expected) in [
            ("- [ ] Úkol `#čeká` #čeká", "- [ ] Úkol `#čeká` #hotovo"),
            ("- [ ] Úkol ` #čeká ` #čeká", "- [ ] Úkol ` #čeká ` #hotovo"),
            ("- [ ] Úkol %% #čeká %% #čeká", "- [ ] Úkol %% #čeká %% #hotovo"),
            ("> - [ ] Úkol `#čeká` #čeká", "> - [ ] Úkol `#čeká` #hotovo"),
        ] {
            let moved = try ViewEditor.apply(
                .updateTask(
                    notePath: "a.md", line: 0, expectedSource: text,
                    change: .setLaneTag(lanes: lanes, tag: "hotovo")),
                to: text + "\n")
            #expect(moved == expected + "\n")
        }
    }

    @Test func aTagInsideAnUnclosedCommentIsRefused() throws {
        let text = "- [ ] Úkol %% poznámka #čeká\npokračování %%\n"
        #expect(throws: ViewEditError.self) {
            try ViewEditor.apply(
                .updateTask(
                    notePath: "a.md", line: 0, expectedSource: "- [ ] Úkol %% poznámka #čeká",
                    change: .setLaneTag(lanes: lanes, tag: "hotovo")),
                to: text)
        }
    }

    // MARK: Finding the task again

    @Test func findsAMovedTaskByItsText() throws {
        let shifted = "Nový řádek\n\n" + plan
        let old = ViewEdit.updateTask(
            notePath: "Tasks/Plan.md", line: 9, expectedSource: source(plan, line: 9),
            change: .setState(.done, today: referenceToday))
        let result = try ViewEditor.apply(old, to: shifted)
        let task = try #require(TaskItem.parseAll(in: result).first { $0.text == "Koupit semínka" })
        #expect(task.state == .done && task.lineNumber == 11)
    }

    @Test func refusesATaskThatChangedOrIsAmbiguous() throws {
        let changed = plan.replacingOccurrences(of: "Koupit semínka", with: "Koupit květiny")
        #expect(throws: ViewEditError.taskNotFound(path: "Tasks/Plan.md", line: 100)) {
            _ = try ViewEditor.apply(
                .updateTask(notePath: "Tasks/Plan.md", line: 100, expectedSource: "x", change: .setDue(nil)),
                to: self.plan)
        }
        #expect(throws: ViewEditError.stale("Tasks/Plan.md:10")) {
            _ = try ViewEditor.apply(
                .updateTask(
                    notePath: "Tasks/Plan.md", line: 9, expectedSource: self.source(self.plan, line: 9),
                    change: .setDue(nil)),
                to: changed)
        }
        // Two identical lines: the requested line is used while it still holds the task ...
        let duplicate = source(plan, line: 17)
        let ok = try ViewEditor.apply(
            .updateTask(notePath: "Tasks/Plan.md", line: 18, expectedSource: duplicate, change: .setDue(nil)), to: plan)
        expectOnlyChanged(plan, ok, lines: [18])
        // ... and refused when the lines moved and the task cannot be told apart.
        #expect(throws: ViewEditError.stale("Tasks/Plan.md:6")) {
            _ = try ViewEditor.apply(
                .updateTask(notePath: "Tasks/Plan.md", line: 5, expectedSource: duplicate, change: .setDue(nil)),
                to: self.plan)
        }
    }

    @Test func aTaskInACodeBlockIsNotATask() {
        let text = "```\n- [ ] Ne úkol\n```\n"
        #expect(throws: ViewEditError.taskNotFound(path: "a.md", line: 1)) {
            _ = try ViewEditor.apply(
                .updateTask(
                    notePath: "a.md", line: 1, expectedSource: "- [ ] Ne úkol",
                    change: .setState(.done, today: referenceToday)),
                to: text)
        }
    }

    @Test func throughTheVaultTheRestOfTheFileIsUntouched() throws {
        let env = try TestVault()
        let original = try env.read("Tasks/Plan.md")
        let editor = ViewEditor(vault: env.vault)
        try editor.apply(
            .updateTask(
                notePath: "Tasks/Plan.md", line: 10, expectedSource: source(original, line: 10),
                change: .setDue(TaskDue(date: day(2026, 12, 14)))))
        let after = try env.read("Tasks/Plan.md")
        expectOnlyChanged(original, after, lines: [10])
        #expect(lines(after)[10] == "- [@] Postavit záhon @2026-12-14 #čeká")
    }

    @Test func windowsLineEndingsAreKeptByThePureEdit() throws {
        let text = "# T\r\n\r\n- [ ] Úkol @2026-12-10\r\n- [ ] Další\r\n"
        let result = try ViewEditor.apply(
            .updateTask(
                notePath: "a.md", line: 2, expectedSource: "- [ ] Úkol @2026-12-10",
                change: .setDue(TaskDue(date: day(2026, 12, 11)))),
            to: text)
        #expect(result == "# T\r\n\r\n- [ ] Úkol @2026-12-11\r\n- [ ] Další\r\n")
    }

    @Test func movesACardWhoseLaneTagIsWrittenDecomposed() throws {
        let text = "- [ ] Úkol #c\u{030C}eka\u{0301} #kolo\n"
        #expect(TaskItem.parseAll(in: text).first?.tags == ["čeká", "kolo"])
        let moved = try ViewEditor.apply(
            .updateTask(
                notePath: "a.md", line: 0, expectedSource: "- [ ] Úkol #c\u{030C}eka\u{0301} #kolo",
                change: .setLaneTag(lanes: lanes, tag: "hotovo")),
            to: text)
        #expect(moved == "- [ ] Úkol #kolo #hotovo\n")
    }

    @Test func reopeningACompletedRecurringTaskTakesBackTheNextOccurrence() throws {
        let note = "- [ ] a @2026-12-11 every week\n- [ ] b\n"
        let done = try edit(.setState(.done, today: referenceToday), line: 0, in: note)
        #expect(TaskItem.parseAll(in: done).count == 3)
        let reopened = try edit(.setState(.open, today: referenceToday), line: 1, in: done)
        #expect(reopened == note)
        let again = try edit(.setState(.done, today: referenceToday), line: 0, in: reopened)
        #expect(again == done)
    }
}
