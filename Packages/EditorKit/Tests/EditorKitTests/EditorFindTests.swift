import Foundation
import Testing

@testable import EditorKit

/// A buffer with a selection that records what the search drew and applied.
@MainActor
private final class FindBuffer: EditorBuffer {
    var text: String
    var selection = NSRange(location: 0, length: 0)
    var shown: [NSRange] = []
    var shownCurrent: NSRange?
    var applied: [TextEdit] = []
    var focused = 0

    init(_ text: String) { self.text = text }

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyCommand(_ edit: TextEdit) {
        applied.append(edit)
        text = edit.applying(to: text)
        selection = edit.selection
    }

    func reveal(_ range: NSRange) { selection = range }

    func currentSelection() -> NSRange? { selection }

    func showSearchMatches(_ ranges: [NSRange], current: NSRange?) {
        shown = ranges
        shownCurrent = current
    }

    func focusEditor() { focused += 1 }
}

/// The find holds its session weakly, like a view model that is owned by the view: the tests keep the sessions.
@MainActor private var sessions: [EditorSession] = []

@MainActor
private func makeFind(_ text: String) -> (find: EditorFind, buffer: FindBuffer) {
    let session = EditorSession(text: text, clock: ManualClock())
    let buffer = FindBuffer(text)
    session.attach(buffer)
    sessions.append(session)
    return (session.find, buffer)
}

private struct PreviewCall {
    var query: String
    var backwards: Bool
}

@MainActor @Suite struct EditorFindTests {
    @Test func typingTheQueryMarksAndSelectsTheFirstMatchFromTheCaret() {
        let (find, buffer) = makeFind("one two one two")
        buffer.selection = NSRange(location: 5, length: 0)
        find.open()
        find.query = "two"
        #expect(find.matches == [NSRange(location: 4, length: 3), NSRange(location: 12, length: 3)])
        #expect(find.current == 1)
        #expect(buffer.selection == NSRange(location: 12, length: 3))
        #expect(buffer.shown.count == 2)
        #expect(buffer.shownCurrent == NSRange(location: 12, length: 3))
    }

    @Test func nextAndPreviousGoAroundTheText() {
        let (find, buffer) = makeFind("a b a b a")
        find.open()
        find.query = "a"
        #expect(buffer.selection == NSRange(location: 0, length: 1))
        find.next()
        #expect(buffer.selection == NSRange(location: 4, length: 1))
        find.next()
        find.next()
        #expect(buffer.selection == NSRange(location: 0, length: 1))
        find.previous()
        #expect(buffer.selection == NSRange(location: 8, length: 1))
    }

    @Test func nextWithoutAQueryOpensTheBar() {
        let (find, _) = makeFind("text")
        find.next()
        #expect(find.isVisible)
    }

    @Test func nextWorksWithTheBarClosedAndDrawsNothing() {
        let (find, buffer) = makeFind("a b a")
        find.open()
        find.query = "a"
        find.close()
        buffer.selection = NSRange(location: 1, length: 0)
        find.next()
        #expect(buffer.selection == NSRange(location: 4, length: 1))
        #expect(buffer.shown.isEmpty)
    }

    @Test func closingRemovesTheMarksAndFocusesTheEditor() {
        let (find, buffer) = makeFind("a a")
        find.open()
        find.query = "a"
        find.close()
        #expect(!find.isVisible)
        #expect(buffer.shown.isEmpty)
        #expect(buffer.focused == 1)
    }

    @Test func invalidRegexIsReportedAndNothingIsMarked() {
        let (find, buffer) = makeFind("(a)")
        find.open()
        find.options.regex = true
        find.query = "("
        #expect(find.isInvalid)
        #expect(find.matches.isEmpty)
        #expect(buffer.shown.isEmpty)
        find.replacement = "x"
        find.replaceAll()
        #expect(buffer.applied.isEmpty)
        find.query = "\\("
        #expect(!find.isInvalid)
        #expect(find.matches.count == 1)
    }

    @Test func replaceCurrentIsOneEditAndGoesToTheNextMatch() {
        let (find, buffer) = makeFind("a-a-a")
        find.open(replace: true)
        find.query = "a"
        find.replacement = "xyz"
        find.replaceCurrent()
        #expect(buffer.applied.count == 1)
        #expect(buffer.text == "xyz-a-a")
        #expect(find.current == 0)
        #expect(buffer.selection == NSRange(location: 4, length: 1))
    }

    @Test func replaceAllIsOneEditAndTheTextDoesNotMatchAnyMore() {
        let (find, buffer) = makeFind("a-a-a")
        find.open(replace: true)
        find.query = "a"
        find.replacement = "b"
        find.replaceAll()
        #expect(buffer.applied.count == 1)
        #expect(buffer.text == "b-b-b")
        #expect(find.matches.isEmpty)
    }

    @Test func replaceAllUsesGroupsOfARegex() {
        let (find, buffer) = makeFind("[[one]] and [[two]]")
        find.open(replace: true)
        find.options.regex = true
        find.query = "\\[\\[(\\w+)\\]\\]"
        find.replacement = "<$1>"
        find.replaceAll()
        #expect(buffer.text == "<one> and <two>")
    }

    @Test func aReadOnlyNoteSearchesButDoesNotReplace() {
        let (find, buffer) = makeFind("a a")
        find.isEditable = false
        find.open(replace: true)
        #expect(!find.showsReplace)
        find.query = "a"
        #expect(find.matches.count == 2)
        find.replacement = "b"
        find.replaceCurrent()
        find.replaceAll()
        #expect(buffer.applied.isEmpty)
        #expect(buffer.text == "a a")
    }

    @Test func theMatchesFollowTheEditedText() {
        let (find, buffer) = makeFind("a")
        find.open()
        find.query = "a"
        buffer.text = "a a a"
        find.textDidChange()
        #expect(find.matches.count == 3)
    }

    @Test func optionsChangeTheMatches() {
        let (find, _) = makeFind("Cat concat")
        find.open()
        find.query = "cat"
        #expect(find.matches.count == 2)
        find.options.wholeWord = true
        #expect(find.matches.count == 1)
        find.options.caseSensitive = true
        #expect(find.matches.isEmpty)
    }

    @Test func thePreviewIsSearchedWhenItIsTheTarget() async {
        let (find, _) = makeFind("a")
        var calls: [PreviewCall] = []
        find.previewSearch = { query, _, backwards in
            calls.append(PreviewCall(query: query, backwards: backwards))
            return false
        }
        find.target = .preview
        #expect(!find.canReplace)
        find.open(replace: true)
        #expect(!find.showsReplace)
        find.query = "zz"
        await Task.yield()
        find.previous()
        await Task.yield()
        #expect(calls.map(\.query) == ["zz", "zz"])
        #expect(calls.map(\.backwards) == [false, true])
    }

    @Test func closingTheBarOfThePreviewFocusesThePreviewNotTheHiddenEditor() {
        let (find, buffer) = makeFind("a")
        var previewFocused = 0
        find.focusPreview = { previewFocused += 1 }
        find.target = .preview
        find.open()
        find.close()
        #expect(previewFocused == 1)
        #expect(buffer.focused == 0)
    }

    @Test func aQueryCarriedToThePreviewIsSearchedThere() async {
        let (find, _) = makeFind("a")
        var queries: [String] = []
        find.previewSearch = { query, _, _ in
            queries.append(query)
            return true
        }
        find.open()
        find.query = "word"
        find.target = .preview
        await Task.yield()
        #expect(queries == ["word"])
        find.close()
        find.open()
        await Task.yield()
        #expect(queries == ["word", "word"])
        #expect(find.previewFound == true)
    }

    @Test func replaceActsOnTheSelectedMatchNotOnTheOneSelectedBefore() {
        let (find, buffer) = makeFind("cat cat")
        find.open(replace: true)
        find.query = "cat"
        find.replacement = "dog"
        #expect(buffer.selection == NSRange(location: 0, length: 3))
        buffer.selection = NSRange(location: 4, length: 3)
        find.selectionDidChange()
        #expect(find.current == 1)
        find.replaceCurrent()
        #expect(buffer.text == "cat dog")
    }

    @Test func replaceWithTheCaretOutsideAMatchOnlyGoesToTheNextOne() {
        let (find, buffer) = makeFind("cat x cat")
        find.open(replace: true)
        find.query = "cat"
        find.replacement = "dog"
        buffer.selection = NSRange(location: 4, length: 0)
        find.selectionDidChange()
        #expect(find.current == nil)
        find.replaceCurrent()
        #expect(buffer.applied.isEmpty)
        #expect(buffer.text == "cat x cat")
        #expect(buffer.selection == NSRange(location: 6, length: 3))
        find.replaceCurrent()
        #expect(buffer.text == "cat x dog")
    }

    @Test func replaceAfterTypingUsesTheMatchesOfTheNewText() {
        let (find, buffer) = makeFind("cat")
        find.open(replace: true)
        find.query = "cat"
        find.replacement = "dog"
        // typed in front of the match; the bar was not told yet
        buffer.text = "the cat"
        buffer.selection = NSRange(location: 4, length: 3)
        find.replaceCurrent()
        #expect(buffer.text == "the dog")
    }

    @Test func replaceWithAStaleSelectionDoesNotDamageTheText() {
        let (find, buffer) = makeFind("cat")
        find.open(replace: true)
        find.query = "cat"
        find.replacement = "dog"
        buffer.text = "xx cat"
        // the old selection (0, 3) is "xx " now and no match
        buffer.selection = NSRange(location: 0, length: 3)
        find.replaceCurrent()
        #expect(buffer.applied.isEmpty)
        #expect(buffer.text == "xx cat")
    }

    /// A preview search that waits until the test lets it go, like one that waits for a render.
    @MainActor private final class Gate {
        var continuations: [CheckedContinuation<Void, Never>] = []
        var wasCancelledOnResume: Bool?

        func wait() async {
            await withCheckedContinuation { continuations.append($0) }
            wasCancelledOnResume = Task.isCancelled
        }

        func releaseAll() {
            let waiting = continuations
            continuations = []
            waiting.forEach { $0.resume() }
        }
    }

    private func suspendedPreview(_ find: EditorFind, _ gate: Gate) async {
        find.previewSearch = { _, _, _ in
            await gate.wait()
            return true
        }
        find.target = .preview
        find.open()
        find.query = "x"
        while gate.continuations.isEmpty { await Task.yield() }
    }

    @Test func aPreviewSearchThatOutlivesTheNoteDoesNotReportAnything() async {
        let (find, _) = makeFind("a")
        let gate = Gate()
        await suspendedPreview(find, gate)
        let task = find.previewTask
        find.detachPreview()
        gate.releaseAll()
        await task?.value
        #expect(gate.wasCancelledOnResume == true)
        #expect(find.previewFound == nil)
        #expect(find.previewSearch == nil)
    }

    @Test func closingTheBarCancelsTheSearchOfThePreview() async {
        let (find, _) = makeFind("a")
        let gate = Gate()
        await suspendedPreview(find, gate)
        let task = find.previewTask
        find.close()
        gate.releaseAll()
        await task?.value
        #expect(gate.wasCancelledOnResume == true)
        #expect(find.previewFound == nil)
    }

    @Test func nextCancelsTheSearchBeforeIt() async {
        let (find, _) = makeFind("a")
        let gate = Gate()
        await suspendedPreview(find, gate)
        let first = find.previewTask
        find.next()
        #expect(first?.isCancelled == true)
        #expect(find.previewTask != nil)
        while gate.continuations.count < 2 { await Task.yield() }
        gate.releaseAll()
        await find.previewTask?.value
        await first?.value
    }

    @Test func switchingBackToTheEditorCancelsTheSearchOfThePreview() async {
        let (find, _) = makeFind("a")
        let gate = Gate()
        await suspendedPreview(find, gate)
        let task = find.previewTask
        find.target = .editor
        #expect(task?.isCancelled == true)
        gate.releaseAll()
        await task?.value
        #expect(find.previewFound == nil)
    }
}
