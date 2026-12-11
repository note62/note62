import Foundation
import TasksKit
import Testing

@testable import ViewsKit

@Suite struct TaskTextEditTests {
    private func apply(_ change: TaskChange, to text: String, line: Int = 0) throws -> String {
        let task = try #require(TaskItem.parseAll(in: text).first { $0.lineNumber == line })
        return try ViewEditor.apply(
            .updateTask(notePath: "A.md", line: line, expectedSource: task.source, change: change), to: text)
    }

    @Test func changesOnlyTheText() throws {
        let text = "- [@] Buy milk @2026-12-12 09:00 !! ^id1\nnext\n"
        let updated = try apply(.setText("Buy oat milk"), to: text)
        #expect(updated == "- [@] Buy oat milk @2026-12-12 09:00 !! ^id1\nnext\n")
    }

    @Test func keepsTheLineEndingTheIndentAndAddsATag() throws {
        let text = "  - [ ] Buy milk #home @2026-12-12\r\n"
        let updated = try apply(.setText("Buy milk #shop"), to: text)
        #expect(updated == "  - [ ] Buy milk #shop #home @2026-12-12\r\n")
    }

    @Test func givesATitleToATaskThatHasOnlyTokens() throws {
        #expect(try apply(.setText("Call"), to: "- [ ] @2026-12-12\n") == "- [ ] Call @2026-12-12\n")
        #expect(try apply(.setText("Call"), to: "- [ ] #home\n") == "- [ ] Call #home\n")
        #expect(try apply(.setText("Call"), to: "- [ ] @2026-12-12 !!\n") == "- [ ] Call @2026-12-12 !!\n")
    }

    @Test func refusesATextThatIsNotJustText() {
        let text = "- [ ] Buy milk @2026-12-12\n"
        #expect(throws: ViewEditError.self) { try apply(.setText("Buy milk @2026-12-20"), to: text) }
        #expect(throws: ViewEditError.self) { try apply(.setText("Buy milk !!!"), to: text) }
        #expect(throws: ViewEditError.self) { try apply(.setText("  "), to: text) }
        #expect(throws: ViewEditError.self) { try apply(.setText("two\nlines"), to: text) }
    }

    @Test func refusesATokenInTheMiddleOfTheText() {
        let text = "- [ ] Buy @2026-12-12 milk\n"
        #expect(throws: ViewEditError.self) { try apply(.setText("Buy oat milk"), to: text) }
    }

    @Test func theSameTextChangesNothing() throws {
        let text = "- [ ] Buy milk @2026-12-12\n"
        #expect(try apply(.setText("Buy milk "), to: text) == text)
    }
}
