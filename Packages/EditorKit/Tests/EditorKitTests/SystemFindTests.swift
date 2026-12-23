import Foundation
import Testing

@testable import EditorKit

/// What the system find panel of iOS asks of `EditorFind`: the query with the options at once, and a replacing
/// that is one edit on notes like the real ones.
@MainActor
private final class UndoableBuffer: EditorBuffer {
    var text: String
    var selection = NSRange(location: 0, length: 0)
    var reveals: [NSRange] = []
    /// The texts before each applied edit, as the undo stack of a text view keeps them.
    var undoStack: [String] = []

    init(_ text: String) { self.text = text }

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyCommand(_ edit: TextEdit) {
        undoStack.append(text)
        text = edit.applying(to: text)
        selection = edit.selection
    }

    func reveal(_ range: NSRange) {
        selection = range
        reveals.append(range)
    }

    func currentSelection() -> NSRange? { selection }

    func undo() { if let previous = undoStack.popLast() { text = previous } }
}

@MainActor private var sessions: [EditorSession] = []

@MainActor
private func make(_ text: String) -> (find: EditorFind, buffer: UndoableBuffer) {
    let session = EditorSession(text: text, clock: ManualClock())
    let buffer = UndoableBuffer(text)
    session.attach(buffer)
    sessions.append(session)
    session.find.open()
    return (session.find, buffer)
}

private let realNote = """
    ---
    title: Žluťoučký kůň
    ---
    # Úkoly 🐎

    - [ ] Zavolat kvůli koním 👩‍👩‍👧 📅 2026-12-01
    - viz [[Kůň a sedlo|kůň]] a [odkaz](https://example.com/kůň)
    Kůň, kůň a KŮŇ.
    """

@MainActor @Suite struct SystemFindTests {
    @Test func replaceAllOnARealNoteIsOneStepOfUndo() {
        let (find, buffer) = make(realNote)
        find.search("kůň", options: SearchOptions())
        #expect(find.matches.count == 7)
        find.replacement = "osel 🫏"
        find.replaceAll()
        #expect(
            buffer.text
                == realNote.replacingOccurrences(of: "kůň", with: "osel 🫏", options: .caseInsensitive))
        #expect(buffer.undoStack.count == 1)
        buffer.undo()
        #expect(buffer.text == realNote)
    }

    @Test func emojiSequencesStayWhole() {
        let (find, buffer) = make("👩‍👩‍👧 doma, 👩‍👩‍👧 venku")
        find.search("👩‍👩‍👧", options: SearchOptions())
        find.replacement = "rodina"
        find.replaceAll()
        #expect(buffer.text == "rodina doma, rodina venku")
    }

    @Test func aMatchFarAwayInALongNoteIsRevealed() {
        let filler = String(repeating: "Řádek s diakritikou a [[odkazem]] 🙂\n", count: 5_000)
        let (find, buffer) = make(filler + "jehla")
        find.search("jehla", options: SearchOptions())
        #expect(find.current == 0)
        #expect(buffer.reveals.last == NSRange(location: (filler as NSString).length, length: 5))
        find.replacement = "seno"
        find.replaceCurrent()
        #expect(buffer.text == filler + "seno")
        buffer.undo()
        #expect(buffer.text == filler + "jehla")
    }

    @Test func theQueryAndTheOptionsAreSearchedOnce() {
        let (find, buffer) = make("Kůň kůň")
        find.search("kůň", options: SearchOptions(caseSensitive: true))
        #expect(find.matches == [NSRange(location: 4, length: 3)])
        #expect(buffer.reveals == [NSRange(location: 4, length: 3)])
    }

    @Test func theSameQueryAgainSearchesTheTextAsItIsNow() {
        let (find, buffer) = make("a")
        find.search("a", options: SearchOptions())
        buffer.text = "a a"
        find.search("a", options: SearchOptions())
        #expect(find.matches.count == 2)
    }

    @Test func anEmptyQueryClearsTheMatches() {
        let (find, _) = make("abc")
        find.search("a", options: SearchOptions())
        find.search("", options: find.options)
        #expect(find.matches.isEmpty)
        #expect(find.current == nil)
    }

    @Test func wordStartMatchesOnlyAtTheBeginningOfAWord() {
        let found = TextSearch.search("kůň", in: "kůň, kůňka, překůň", options: SearchOptions(wordStart: true))
        #expect(found == .matches([NSRange(location: 0, length: 3), NSRange(location: 5, length: 3)]))
    }
}
