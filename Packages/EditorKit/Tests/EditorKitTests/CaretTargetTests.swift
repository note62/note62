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
        #expect(CaretTarget.line(0).offset(in: text) == 0)
        #expect(CaretTarget.line(1).offset(in: text) == 4)
        #expect(CaretTarget.line(2).offset(in: text) == 5)
    }

    @Test func theEmptyLineAfterTheLastLineBreakIsReachable() {
        #expect(CaretTarget.line(3).offset(in: text) == text.length)
        #expect(CaretTarget.line(9).offset(in: text) == text.length)
        #expect(CaretTarget.line(2).offset(in: "# T\n\n" as NSString) == 5)
    }

    @Test func endAndEmptyText() {
        #expect(CaretTarget.end.offset(in: text) == text.length)
        #expect(CaretTarget.line(2).offset(in: "" as NSString) == 0)
    }

    @Test func theCaretWaitsForTheTextView() {
        let session = EditorSession(text: "a\nb\n")
        session.placeCaret(.line(1))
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
}
