import Foundation
import Testing

@testable import EditorKit

@MainActor
private func makeSession(_ text: String) -> (EditorSession, StringBuffer) {
    let session = EditorSession(text: text, clock: ManualClock())
    let buffer = StringBuffer()
    session.attach(buffer)
    return (session, buffer)
}

@MainActor @Suite struct SessionTextAccessTests {
    @Test func textIsTheBufferTextAndSurvivesDetach() {
        let (session, buffer) = makeSession("one")
        buffer.text += "!"
        session.userDidEdit()
        #expect(session.text == "one!")
        session.detach()
        #expect(session.text == "one!")
    }

    @Test func textChangesAreReported() {
        let (session, buffer) = makeSession("one")
        var count = 0
        session.onTextChange = { count += 1 }
        buffer.text += "!"
        session.userDidEdit()
        #expect(count == 1)
        session.open(text: "two")
        #expect(count == 2)
        session.externalChange("three")
        #expect(count == 3)
    }

    @Test func toggleTaskChangesTheTaskOnTheLine() {
        let (session, buffer) = makeSession("# T\n- [ ] one\n- [ ] two\n")
        #expect(session.toggleTask(atLine: 2))
        #expect(buffer.text.contains("- [ ] one\n- [x] two"))
        #expect(!session.toggleTask(atLine: 0))
        #expect(!session.toggleTask(atLine: 99))
    }

    @Test func toggleTaskOfARecurringTaskKeepsTheSeries() {
        let (session, buffer) = makeSession("# T\n- [ ] a @2026-12-11 every day\n")
        #expect(session.toggleTask(atLine: 1))
        let lines = buffer.text.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[1].hasPrefix("- [ ] a @") && lines[1].hasSuffix(" every day"))
        #expect(lines[2].hasPrefix("- [x] a @2026-12-11 every day done:"))
    }

    @Test func anOwnChangeOfTheFileIsAbsorbedWithoutAConflict() {
        let (session, buffer) = makeSession("one\ntwo\n")
        buffer.text += "!"
        session.userDidEdit()
        #expect(session.absorbOwnChange(disk: "ONE\ntwo\n", merged: "ONE\ntwo\n!"))
        #expect(buffer.text == "ONE\ntwo\n!")
        #expect(session.conflict == nil)
        #expect(session.isDirty)
        #expect(session.baseline == "ONE\ntwo\n")
        // The file as it is reported again is the baseline, not a change.
        #expect(session.externalChange("ONE\ntwo\n") == .unchanged)
        #expect(session.conflict == nil)
    }

    @Test func applyTextChangeReplacesOnlyWhatDiffers() {
        let (session, buffer) = makeSession("# T\n- [ ] one\n- [ ] two\n")
        #expect(session.applyTextChange(to: "# T\n- [x] one done:2026-12-11\n- [ ] two\n"))
        #expect(buffer.text == "# T\n- [x] one done:2026-12-11\n- [ ] two\n")
        #expect(!session.applyTextChange(to: buffer.text))
    }

    @Test func applyTextChangeWithoutATextViewEditsTheRetainedText() {
        let (session, _) = makeSession("# T\n- [ ] one\n")
        session.detach()
        #expect(session.applyTextChange(to: "# T\n- [x] one\n"))
        #expect(session.text == "# T\n- [x] one\n")
        #expect(session.isDirty, "the change is an edit of the user, saved by the autosave")
        #expect(!session.applyTextChange(to: "# T\n- [x] one\n"))
        let never = EditorSession(text: "a", clock: ManualClock())
        #expect(never.applyTextChange(to: "b") && never.text == "b" && never.isDirty)
    }

    @Test func replacingKeepsSurrogatePairsWhole() {
        let edit = TextEdit.replacing("a😀b", with: "a😁b", selection: NSRange(location: 0, length: 0))
        #expect(edit.range == NSRange(location: 1, length: 2))
        #expect(edit.replacement == "😁")
        let same = TextEdit.replacing("abc", with: "abc", selection: NSRange(location: 1, length: 0))
        #expect(same.range.length == 0 && same.replacement.isEmpty)
        #expect(TextEdit.replacing("", with: "x", selection: NSRange(location: 1, length: 0)).replacement == "x")
    }
}
