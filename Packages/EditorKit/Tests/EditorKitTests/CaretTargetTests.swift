import Foundation
import Testing

@testable import EditorKit

@MainActor
private final class CaretBuffer: EditorBuffer {
    var text = ""
    var caret: Int?

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func placeCaret(at location: Int) { caret = location }
}

@MainActor
@Suite struct CaretTargetTests {
    private let text = "# T\n\nthird\n" as NSString

    @Test func lineStarts() {
        #expect(CaretTarget.line(DiskLine(0)).offset(in: text) == 0)
        #expect(CaretTarget.line(DiskLine(1)).offset(in: text) == 4)
        #expect(CaretTarget.line(DiskLine(2)).offset(in: text) == 5)
    }

    @Test func theEmptyLineAfterTheLastLineBreakIsReachable() {
        #expect(CaretTarget.line(DiskLine(3)).offset(in: text) == text.length)
        #expect(CaretTarget.line(DiskLine(9)).offset(in: text) == text.length)
        #expect(CaretTarget.line(DiskLine(2)).offset(in: "# T\n\n" as NSString) == 5)
    }

    @Test func endAndEmptyText() {
        #expect(CaretTarget.end.offset(in: text) == text.length)
        #expect(CaretTarget.line(DiskLine(2)).offset(in: "" as NSString) == 0)
    }

    @Test func theCaretWaitsForTheTextView() {
        let session = EditorSession(text: "a\nb\n")
        session.placeCaret(.line(DiskLine(1)))
        let buffer = CaretBuffer()
        session.attach(buffer)
        #expect(buffer.caret == 2)
    }

    @Test func theCaretIsPlacedAtOnceInAnAttachedView() {
        let session = EditorSession(text: "a\nb\n")
        let buffer = CaretBuffer()
        session.attach(buffer)
        session.placeCaret(.end)
        #expect(buffer.caret == 4)
    }

    @Test func textInsertedBeforeTheViewGoesToTheWaitingCaret() {
        let session = EditorSession(text: "a\nb\n")
        session.placeCaret(.end)
        session.insertAtSelection("![[x.png]]")
        #expect(session.text == "a\nb\n![[x.png]]")
        let buffer = CaretBuffer()
        session.attach(buffer)
        #expect(buffer.caret == 14, "behind the inserted text")
    }
}
