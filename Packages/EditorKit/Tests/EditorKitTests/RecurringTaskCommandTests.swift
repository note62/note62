import Foundation
import Testing

@testable import EditorKit

/// ⌘Enter on a recurring task (docs/07, "Opakování"): the line is completed and the next occurrence is inserted
/// above it, as one edit.
@Suite struct RecurringTaskCommandTests {
    @Test func completingARecurringTaskInsertsTheNextOccurrenceAbove() {
        let result = run(.toggleTask, "před\n- [ ] Promazat řetěz @2026-12-11 every week #kolo|\npo\n")
        #expect(
            result == "před\n- [ ] Promazat řetěz @2026-12-18 every week #kolo|\n"
                + "- [x] Promazat řetěz @2026-12-11 every week #kolo done:2026-12-11\npo\n")
    }

    @Test func inProgressRecurringTaskIsCompletedToo() {
        let result = run(.toggleTask, "- [@] Zalít @2026-12-11 every day|", today: "2026-12-11")
        #expect(result == "- [ ] Zalít @2026-12-12 every day|\n- [x] Zalít @2026-12-11 every day done:2026-12-11")
    }

    @Test func nextDateIsNeverInThePast() {
        let result = run(.toggleTask, "- [ ] a @2026-11-01 every week|", today: "2026-12-11")
        // 2026-11-01 + n weeks: the first one that is today or later is 2026-12-13
        #expect(result == "- [ ] a @2026-12-13 every week|\n- [x] a @2026-11-01 every week done:2026-12-11")
    }

    @Test func recurringTaskInAQuoteKeepsThePrefixAndLineEndings() {
        let result = run(.toggleTask, "> - [ ] a @2026-12-11 every day|\r\n> b\r\n", today: "2026-12-11")
        #expect(
            result == "> - [ ] a @2026-12-12 every day|\r\n> - [x] a @2026-12-11 every day done:2026-12-11\r\n> b\r\n")
    }

    @Test func reopeningADoneRecurringTaskIsAPlainToggle() {
        let result = run(.toggleTask, "- [x] a @2026-12-11 every week done:2026-12-11|")
        #expect(result == "- [ ] a @2026-12-11 every week|")
    }

    @Test func reopeningACompletedRecurringTaskRemovesTheNextOccurrence() {
        let completed = "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-11|\n"
        #expect(run(.toggleTask, completed, today: "2026-12-11") == "- [ ] a @2026-12-11 every week|\n")
        #expect(run(.setTask(.inProgress), completed, today: "2026-12-11") == "- [@] a @2026-12-11 every week|\n")
        // the occurrence was edited: nothing is removed
        let edited = completed.replacingOccurrences(of: "- [ ] a @2026-12-18", with: "- [ ] a b @2026-12-18")
        #expect(
            run(.toggleTask, edited, today: "2026-12-11")
                == "- [ ] a b @2026-12-18 every week\n- [ ] a @2026-12-11 every week|\n")
    }

    @Test func reopeningKeepsTheCaretOnTheTaskWhateverItsPlace() {
        let tail = "- [x] a @2026-12-11 every week done:2026-12-11\n"
        let head = "x\n- [ ] a @2026-12-18 every week\n"
        #expect(
            run(.toggleTask, head + "- [x] |a @2026-12-11 every week done:2026-12-11\n")
                == "x\n- [ ] |a @2026-12-11 every week\n")
        #expect(
            run(.toggleTask, head + "- [x] a @2026-12-11 every week|" + " done:2026-12-11\n")
                == "x\n- [ ] a @2026-12-11 every week|\n")
        #expect(
            run(.toggleTask, head + tail.replacingOccurrences(of: "\n", with: "|\n"))
                == "x\n- [ ] a @2026-12-11 every week|\n")
    }

    @Test func reopeningKeepsTheCaretInAQuoteWithCRLF() {
        let note = "> - [ ] a @2026-12-18 every week\r\n> - [x] a @2026-12-11 every week| done:2026-12-11\r\n> b\r\n"
        #expect(run(.toggleTask, note) == "> - [ ] a @2026-12-11 every week|\r\n> b\r\n")
    }

    @Test func aPlainTaskIsNotRecurring() {
        #expect(run(.toggleTask, "- [ ] a @2026-12-11|") == "- [x] a @2026-12-11 done:2026-12-11|")
    }

    @Test func theEditIsMinimal() {
        let head = String(repeating: "řádek\n", count: 50)
        let text = head + "- [ ] a @2026-12-11 every day\nkonec\n"
        let edit = EditorCommands.edit(
            .toggleTask, in: text as NSString, selection: NSRange(location: (head as NSString).length + 3, length: 0),
            context: EditorContext(lineKind: .plain, today: "2026-12-11"))
        #expect(edit != nil)
        #expect((edit?.range.location ?? 0) >= (head as NSString).length)
        #expect((edit?.range.length ?? 99) < 30)
    }
}
