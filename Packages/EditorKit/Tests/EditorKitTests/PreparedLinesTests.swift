import Foundation
import Testing

#if canImport(AppKit)
import AppKit
#endif

@testable import EditorKit

/// Lines of the file reach the right line of the editor while it shows what ``EditorSession/prepare`` adds (the stable
/// ID, docs/02), and the save repairs what the user removed, except a text that undo or redo made.
@MainActor @Suite struct PreparedLinesTests {
    private static let key = "note62-id: x"

    /// A stand-in for the stable ID: a frontmatter with the key is added, the key goes first into one without it, and a
    /// key with another value is replaced in place.
    private static func prepare(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.first == "---", let closing = lines.dropFirst().firstIndex(of: "---") else {
            return "---\n\(key)\n---\n" + text
        }
        if let index = lines[1..<closing].firstIndex(where: { $0.hasPrefix("note62-id:") }) {
            lines[index] = key
        } else {
            lines.insert(key, at: 1)
        }
        return lines.joined(separator: "\n")
    }

    private let clock = ManualClock()

    private func open(_ text: String) -> (EditorSession, StringBuffer) {
        let session = EditorSession(text: text, clock: clock, prepare: Self.prepare)
        let buffer = StringBuffer()
        session.attach(buffer)
        return (session, buffer)
    }

    @Test func aFrontmatterAddedAtTheTopMovesEveryLineBy3() {
        let (session, buffer) = open("# A\n- [ ] one\n")
        #expect(buffer.text == "---\nnote62-id: x\n---\n# A\n- [ ] one\n")
        #expect(session.editorLine(DiskLine(0)) == 3)
        #expect(session.editorLine(DiskLine(1)) == 4)
        #expect(session.editorLine(.disk(DiskLine(1))) == 4)
        #expect(session.editorLine(.editor(1)) == 1)
    }

    @Test func aKeyAddedToAFrontmatterMovesTheLinesBelowItBy1() {
        let (session, _) = open("---\ntitle: A\n---\nBody\n")
        #expect(session.editorLine(DiskLine(0)) == 0)
        #expect(session.editorLine(DiskLine(1)) == 2)
        #expect(session.editorLine(DiskLine(3)) == 4)
    }

    @Test func aKeyReplacedInPlaceMovesNothing() {
        let (session, buffer) = open("---\nnote62-id: 42\n---\nBody\n")
        #expect(buffer.text == "---\nnote62-id: x\n---\nBody\n")
        #expect(session.editorLine(DiskLine(3)) == 3)
    }

    @Test func afterTheSaveTheLinesAreThoseOfTheFile() throws {
        let (session, buffer) = open("# A\n")
        buffer.text += "more\n"
        session.userDidEdit()
        session.flush()
        session.didSave(try #require(session.inFlight))
        #expect(session.baseline == "---\nnote62-id: x\n---\n# A\nmore\n")
        #expect(session.editorLine(DiskLine(3)) == 3)
    }

    @Test func theCaretOfALineOfTheFileLandsOnThatLine() {
        let session = EditorSession(text: "# A\nnext\n", clock: clock, prepare: Self.prepare)
        let buffer = CaretRecorder()
        session.attach(buffer)
        session.placeCaret(.line(DiskLine(1)))
        // "---\nnote62-id: x\n---\n# A\n" comes before "next".
        #expect(buffer.caret == ("---\nnote62-id: x\n---\n# A\n" as NSString).length)
    }

    @Test func theSaveRepairsTheKeyTheUserRemoved() {
        let (session, buffer) = open("---\nnote62-id: x\ntitle: A\n---\nBody\n")
        buffer.text = "---\ntitle: A\n---\nBody\n"
        session.userDidEdit()
        session.flush()
        #expect(session.inFlight?.text == "---\nnote62-id: x\ntitle: A\n---\nBody\n")
        #expect(buffer.text == "---\nnote62-id: x\ntitle: A\n---\nBody\n")
    }

    @Test func aTextThatUndoMadeIsSavedAsItIs() {
        let (session, buffer) = open("Body\n")
        buffer.text = "Body\n"
        session.userDidEdit(undoing: true)
        session.flush()
        #expect(session.inFlight?.text == "Body\n")
        #expect(buffer.text == "Body\n")
        // While the editor does not show the key, its lines are those of the file.
        #expect(session.editorLine(DiskLine(0)) == 0)
    }

    #if canImport(AppKit)
    /// The real undo of a text view: the repair is a step of its own; ⌘Z removes it and the save keeps it removed, ⌘⇧Z
    /// brings it back, and the next real edit repairs again.
    @Test func undoAndRedoOfTheRepairInATextView() throws {
        let session = EditorSession(text: "Body\n", clock: clock, prepare: Self.prepare)
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        defer { window.contentView = nil }
        let textView = controller.textView
        let manager = try #require(textView.undoManager)
        // Undo groups by event, as in the app: one pass of the run loop ends the event.
        func step() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        func undo() {
            manager.undo()
            step()
        }
        func redo() {
            manager.redo()
            step()
        }
        func save() -> String? {
            session.flush()
            guard let request = session.inFlight else { return nil }
            session.didSave(request)
            step()
            return request.text
        }
        let repaired = "---\nnote62-id: x\n---\nBody\n"
        #expect(textView.string == repaired)

        // The user deletes the frontmatter: the save puts it back, as a step of undo of its own.
        textView.setSelectedRange(NSRange(location: 0, length: 21))
        textView.deleteBackward(nil)
        step()
        #expect(textView.string == "Body\n")
        #expect(save() == repaired)
        #expect(textView.string == repaired)

        // ⌘Z undoes the repair only, and the save that follows does not put it back.
        undo()
        #expect(textView.string == "Body\n")
        #expect(save() == "Body\n")
        #expect(textView.string == "Body\n")

        // ⌘⇧Z: the frontmatter is back and saved as it is.
        redo()
        #expect(textView.string == repaired)
        #expect(save() == repaired)

        // ⌘Z again, then a real edit: the save repairs again.
        undo()
        #expect(save() == "Body\n")
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        textView.insertText("x", replacementRange: NSRange(location: 5, length: 0))
        step()
        #expect(save() == "---\nnote62-id: x\n---\nBody\nx")
        #expect(textView.string == "---\nnote62-id: x\n---\nBody\nx")
    }
    #endif
}

@MainActor
private final class CaretRecorder: EditorBuffer {
    var text = ""
    var caret: Int?

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func placeCaret(at location: Int) { caret = location }
}
