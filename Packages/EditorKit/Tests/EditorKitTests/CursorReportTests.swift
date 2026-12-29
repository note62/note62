#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

/// The editor says where the caret is when it or the text moves, so that nothing has to poll (#1454).
@MainActor
@Suite struct CursorReportTests {
    @MainActor
    private final class Fixture {
        let session: EditorSession
        let controller: EditorController
        var reports: [EditorCursor] = []

        init(_ text: String) {
            session = EditorSession(text: text, clock: ManualClock())
            controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
            session.onCursorChange = { [unowned self] in reports.append($0) }
        }

        func select(_ location: Int, _ length: Int = 0) {
            controller.textView.setSelectedRange(NSRange(location: location, length: length))
        }

        func type(_ text: String) {
            controller.textView.insertText(text, replacementRange: controller.textView.selectedRange())
        }

        var position: [Int] { [session.cursor.line, session.cursor.column] }
    }

    @Test func followsAMoveOfTheCaret() {
        let fixture = Fixture("one\ntwo\nthree")
        fixture.select(6)
        #expect(fixture.position == [2, 3])
        fixture.select(13)
        #expect(fixture.position == [3, 6])
        fixture.select(0, 5)
        #expect(fixture.position == [1, 1])
        #expect(fixture.reports.last?.selection == NSRange(location: 0, length: 5))
    }

    @Test func followsTypingAndNewLines() {
        let fixture = Fixture("one\ntwo")
        fixture.select(3)
        fixture.type("!")
        #expect(fixture.position == [1, 5])
        fixture.type("\n")
        #expect(fixture.position == [2, 1])
        fixture.select(8)
        #expect(fixture.position == [3, 3])
    }

    @Test func followsATextThatArrivesFromDisk() {
        let fixture = Fixture("one")
        fixture.select(3)
        _ = fixture.session.externalChange("zero\none")
        #expect(fixture.position == [2, 4])
    }

    @Test func followsAnotherNoteInTheSameEditor() {
        let fixture = Fixture("one\ntwo\nthree")
        fixture.select(13)
        fixture.session.open(text: "a\nb")
        fixture.select(3)
        #expect(fixture.position == [2, 2])
    }

    @Test func aViewMadeAgainShowsTheSamePlace() {
        let fixture = Fixture("one\ntwo\nthree")
        fixture.select(6)
        let again = EditorController(session: fixture.session, configuration: EditorConfiguration(), appearance: .light)
        again.textView.setSelectedRange(NSRange(location: 10, length: 0))
        #expect(fixture.session.cursor.line == 3)
        #expect(fixture.session.cursor.column == 3)
    }

    @Test func countsTheLinesOfATextChangedWithoutAView() {
        let fixture = Fixture("one\ntwo")
        fixture.select(5)
        fixture.session.detach()
        fixture.session.applyTextChange(to: "zero\n\none\ntwo")
        // The caret keeps its offset: the empty second line of the new text.
        #expect(fixture.session.cursor.line == 2)
        #expect(fixture.session.cursor.column == 1)
    }

    @Test func anIdleEditorReportsNothing() async throws {
        let fixture = Fixture("one\ntwo")
        fixture.select(5)
        let count = fixture.reports.count
        fixture.select(5)
        try await Task.sleep(for: .milliseconds(700))
        #expect(fixture.reports.count == count)
    }
}
#endif
