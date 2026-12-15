import Testing

@testable import TasksKit

private let today = TaskDate("2026-12-10")!

private func complete(_ note: String, line: Int, _ day: TaskDate = today) -> String? {
    TaskItem.completeRecurring(in: note, line: line, today: day)?.text
}

private func reopen(_ note: String, line: Int, to state: TaskState = .open, _ day: TaskDate = today) -> String? {
    TaskItem.reopenRecurring(in: note, line: line, to: state, today: day)
}

@Suite struct TaskReopenRecurringTests {
    @Test func completeReopenCompleteGivesExactlyTwoLines() throws {
        let original = "- [ ] test @2026-12-11 12:30 every week !!\n"
        let completed = try #require(complete(original, line: 0))
        #expect(completed.split(separator: "\n").count == 2)
        let reopened = try #require(reopen(completed, line: 1))
        #expect(reopened == original)
        let again = try #require(complete(reopened, line: 0))
        #expect(again == completed)
        #expect(again.split(separator: "\n").count == 2)
    }

    @Test func repeatedToggling() throws {
        var note = "- [ ] a @2026-12-10 every day\n"
        for _ in 0..<5 {
            note = try #require(complete(note, line: 0))
            note = try #require(reopen(note, line: 1))
        }
        #expect(note == "- [ ] a @2026-12-10 every day\n")
    }

    @Test func reopeningToInProgress() throws {
        let completed = try #require(complete("- [ ] a @2026-12-11 every week\n", line: 0))
        #expect(reopen(completed, line: 1, to: .inProgress) == "- [@] a @2026-12-11 every week\n")
    }

    @Test func taskWithoutDueDateCountsFromTheDoneDate() throws {
        let original = "- [ ] filter every week\n"
        let completed = try #require(complete(original, line: 0))
        // reopened on another day: the occurrence is still recognized by the `done:` date of the line
        let later = TaskDate("2026-12-12")!
        #expect(reopen(completed, line: 1, later) == original)
    }

    @Test func indentQuoteAndCRLF() throws {
        for original in [
            "- [ ] top\r\n  - [ ] a @2026-12-11 every week\r\n  - [ ] sub\r\n", "> - [ ] a @2026-12-11 every week\n",
            "1. [ ] a @2026-12-11 every week",
        ] {
            let line = original.hasPrefix("- [ ] top") ? 1 : 0
            let completed = try #require(complete(original, line: line))
            #expect(reopen(completed, line: line + 1) == original)
        }
    }

    @Test func subtasksStayInPlace() throws {
        let original = "- [ ] a @2026-12-11 every week\n  - [ ] sub\n  note\n- [ ] other\n"
        let completed = try #require(complete(original, line: 0))
        #expect(reopen(completed, line: 1) == original)
    }

    @Test func editedOccurrenceIsNotRemoved() throws {
        let completed = try #require(complete("- [ ] a @2026-12-11 every week\n", line: 0))
        let edited = completed.replacingOccurrences(of: "- [ ] a @2026-12-18", with: "- [ ] a edited @2026-12-18")
        #expect(edited != completed)
        #expect(reopen(edited, line: 1) == nil)
        let moved = completed.replacingOccurrences(of: "@2026-12-18", with: "@2026-12-20")
        #expect(reopen(moved, line: 1) == nil)
    }

    @Test func completedOccurrenceIsNotRemoved() throws {
        let completed = try #require(complete("- [ ] a @2026-12-11 every week\n", line: 0))
        let closed = completed.replacingOccurrences(of: "- [ ] a @2026-12-18", with: "- [x] a @2026-12-18")
        #expect(reopen(closed, line: 1) == nil)
    }

    @Test func notARecurringDoneTask() {
        #expect(reopen("- [ ] a\n- [x] a every week done:2026-12-10\n", line: 1) == nil)
        #expect(reopen("- [x] a done:2026-12-10\n", line: 0) == nil)
        let note = "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-10\n"
        #expect(reopen(note, line: 1, to: .done) == nil)
    }

    @Test func completionDoesNotInsertAnIdenticalNeighbour() throws {
        let note = "- [ ] a @2026-12-18 every week\n- [ ] a @2026-12-11 every week\n"
        let result = try #require(TaskItem.completeRecurring(in: note, line: 1, today: today))
        #expect(result.text == "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-10\n")
        #expect(result.openLine == 0)
        #expect(result.completedLine == 1)
        #expect(result.nextDue.date == TaskDate("2026-12-18"))
    }

    @Test func differentNeighbourDoesNotBlockTheInsertion() throws {
        let note = "- [ ] a @2026-12-19 every week\n- [ ] a @2026-12-11 every week\n"
        let text = try #require(complete(note, line: 1))
        #expect(text.split(separator: "\n").count == 3)
    }

    @Test(arguments: [
        "- [ ] a @2026-12-11 every day\n", "- [ ] a @2026-12-11 every 2 weeks\n",
        "- [ ] a @2026-12-11 every mon,thu\n", "- [ ] a @2026-01-31 every month\n", "- [ ] a @2026-11-01 every week\n",
        "- [ ] a @2024-02-29 every year\n", "- [ ] a every week\n", "- [ ] a @2026-12-11 09:30 every day !!! #t\n",
    ])
    func everyRuleCompletesAndReopensToTheOriginal(original: String) throws {
        let completed = try #require(complete(original, line: 0))
        #expect(completed.split(separator: "\n").count == 2)
        #expect(reopen(completed, line: 1) == original)
        #expect(complete(try #require(reopen(completed, line: 1)), line: 0) == completed)
    }

    @Test func reopeningWithoutADoneTokenUsesToday() {
        let note = "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week\n"
        #expect(reopen(note, line: 1) == "- [ ] a @2026-12-11 every week\n")
    }

    @Test func completingATaskWithoutADueDateSkipsAnExistingOccurrence() throws {
        let note = "- [ ] a every week @2026-12-17\n- [ ] a every week\n"
        let result = try #require(TaskItem.completeRecurring(in: note, line: 1, today: today))
        #expect(result.text == "- [ ] a every week @2026-12-17\n- [x] a every week done:2026-12-10\n")
        #expect(result.openLine == 0)
    }

    @Test func aTaskWhoseTextWasEditedAfterTheCompletionKeepsItsNeighbour() throws {
        let completed = try #require(complete("- [ ] a @2026-12-11 every week\n", line: 0))
        let edited = completed.replacingOccurrences(of: "- [x] a ", with: "- [x] a b ")
        #expect(reopen(edited, line: 1) == nil)
    }

    @Test func cancelledAndPlainTasksAreNotReopened() {
        let note = "- [ ] a @2026-12-18 every week\n- [-] a @2026-12-11 every week\n"
        #expect(reopen(note, line: 1) == nil)
        #expect(reopen("- [ ] a\n- [x] a done:2026-12-10\n", line: 1) == nil)
    }

    /// A postponed repeating task that is completed does not end its series: the next occurrence is open.
    @Test func completingAPostponedRepeatingTaskAddsTheNextOccurrence() throws {
        let completed = try #require(complete("- [~] test @2026-12-11 every week\n", line: 0))
        #expect(completed.hasPrefix("- [ ] test @2026-12-18 every week\n- [x] test @2026-12-11 every week"))
    }
}
