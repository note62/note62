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

    @Test func aStaleLineFailsInsteadOfChangingANeighbour() {
        let (session, buffer) = makeSession("# T\n- [ ] one\n- [ ] two\n")
        let before = buffer.text
        // the caller saw "two" on line 1 (a line above it is gone since): nothing changes
        #expect(!session.toggleTask(atLine: 1, expecting: "- [ ] two"))
        #expect(!session.setTask(atLine: 1, to: .cancelled, expecting: "- [ ] two"))
        #expect(!session.setTask(atLine: 1, to: .done, expecting: "- [ ] two"))
        #expect(buffer.text == before)
        // the line it saw is still there: the change lands
        #expect(session.toggleTask(atLine: 2, expecting: "- [ ] two"))
        #expect(buffer.text.contains("- [ ] one\n- [x] two"))
        #expect(session.setTask(atLine: 1, to: .inProgress, expecting: "- [ ] one"))
        #expect(buffer.text.contains("- [@] one\n"))
    }

    @Test func toggleTaskOfARecurringTaskKeepsTheSeries() {
        let (session, buffer) = makeSession("# T\n- [ ] a @2026-12-11 every day\n")
        #expect(session.toggleTask(atLine: 1))
        let lines = buffer.text.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[1].hasPrefix("- [ ] a @") && lines[1].hasSuffix(" every day"))
        #expect(lines[2].hasPrefix("- [x] a @2026-12-11 every day done:"))
    }

    @Test func setTaskWritesTheChosenStateLikeTheShortcutsDo() {
        let (session, buffer) = makeSession("# T\n- [ ] one\n- [x] two done:2026-12-01\n")
        #expect(session.setTask(atLine: 1, to: .inProgress))
        #expect(buffer.text.contains("- [@] one\n"))
        #expect(session.setTask(atLine: 1, to: .cancelled))
        #expect(buffer.text.contains("- [-] one\n"))
        // a task that was done loses `done:` when it is opened again
        #expect(session.setTask(atLine: 2, to: .open))
        #expect(buffer.text.contains("- [ ] two\n"))
        // the state it has already, a line that is no task and a line beyond the text change nothing
        let before = buffer.text
        #expect(!session.setTask(atLine: 1, to: .cancelled))
        #expect(!session.setTask(atLine: 0, to: .done))
        #expect(!session.setTask(atLine: 99, to: .done))
        #expect(buffer.text == before)
    }

    @Test func setTaskToDoneIsTheClickOnTheCircle() {
        let (session, buffer) = makeSession("- [@] a\n- [ ] r @2026-12-11 every day\n- [-] c\n")
        #expect(session.setTask(atLine: 0, to: .done))
        #expect(buffer.text.hasPrefix("- [x] a done:"))
        // a recurring task keeps its series: done here, a new open occurrence above it
        #expect(session.setTask(atLine: 1, to: .done))
        let lines = buffer.text.split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(lines[1].hasPrefix("- [ ] r @") && lines[1].hasSuffix(" every day"))
        #expect(lines[2].hasPrefix("- [x] r @2026-12-11 every day done:"))
        // a cancelled task is done by the marker (and `done:`) only
        #expect(session.setTask(atLine: 3, to: .done))
        #expect(buffer.text.contains("- [x] c done:"))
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
