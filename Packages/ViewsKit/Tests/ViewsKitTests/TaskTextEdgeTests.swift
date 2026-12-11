import Foundation
import TasksKit
import Testing

@testable import ViewsKit

@Suite struct TaskTextEdgeTests {
    private func apply(_ change: TaskChange, to text: String, line: Int = 0) throws -> String {
        let task = try #require(TaskItem.parseAll(in: text).first { $0.lineNumber == line })
        return try ViewEditor.apply(
            .updateTask(notePath: "A.md", line: line, expectedSource: task.source, change: change), to: text)
    }

    @Test func textThatIsAlsoInsideATokenBeforeIt() throws {
        let text = "- [ ] @2026-12-12 12\n"
        #expect(try apply(.setText("twelve"), to: text) == "- [ ] @2026-12-12 twelve\n")
        let tagged = "- [ ] #a a\n"
        #expect(try apply(.setText("b"), to: tagged) == "- [ ] #a b\n")
        let recurring = "- [ ] every week week\n"
        #expect(try apply(.setText("w"), to: recurring) == "- [ ] every week w\n")
    }

    @Test func quoteNumberedAndEmoji() throws {
        #expect(try apply(.setText("bar"), to: "> - [ ] foo @2026-12-12\n") == "> - [ ] bar @2026-12-12\n")
        #expect(try apply(.setText("bar"), to: "1. [ ] foo\n") == "1. [ ] bar\n")
        #expect(try apply(.setText("😀 bar"), to: "- [ ] 😀 foo !!\n") == "- [ ] 😀 bar !!\n")
        #expect(try apply(.setText("Café"), to: "- [ ] Cafe\n") == "- [ ] Café\n")
    }

    @Test func decomposedTextInTheNote() throws {
        let text = "- [ ] Cafe\u{301} @2026-12-12\n"
        #expect(try apply(.setText("Tea"), to: text) == "- [ ] Tea @2026-12-12\n")
    }

    @Test func recurringTaskDone() throws {
        let text = "- [ ] Water @2026-12-12 every week\n"
        let today = TaskDate(year: 2026, month: 12, day: 12)!
        let updated = try apply(.setState(.done, today: today), to: text)
        #expect(updated == "- [ ] Water @2026-12-19 every week\n- [x] Water @2026-12-12 every week done:2026-12-12\n")
    }
}
