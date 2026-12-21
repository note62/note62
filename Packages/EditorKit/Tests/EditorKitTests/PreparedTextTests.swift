import Foundation
import Testing

@testable import EditorKit

/// What the app adds to the text of the file before the editor shows it (the stable ID, docs/02) is no edit: the note
/// stays saved and nothing is written until the user edits; the first save after an edit carries it.
@MainActor @Suite struct PreparedTextTests {
    private static let line = "id: 1\n"
    private static func prepare(_ text: String) -> String { text.hasPrefix(line) ? text : line + text }

    private let clock = ManualClock()
    private let recorder = Recorder()

    private func makePrepared(_ text: String) -> (EditorSession, StringBuffer) {
        let session = EditorSession(text: text, clock: clock, prepare: Self.prepare)
        let buffer = StringBuffer()
        let recorder = recorder
        session.onEvent = { recorder.events.append($0) }
        session.attach(buffer)
        return (session, buffer)
    }

    /// Lets every timer run out: nothing that is waiting may save.
    private func expectNoSave(_ recorder: Recorder, _ clock: ManualClock) async {
        await settle()
        clock.advance(by: .seconds(60))
        await settle()
        #expect(recorder.saves.isEmpty)
        #expect(recorder.events.isEmpty)
    }

    @Test func openingShowsThePreparedTextWithoutAnEdit() async {
        let (session, buffer) = makePrepared("Body\n")
        #expect(buffer.text == "id: 1\nBody\n")
        #expect(session.text == "id: 1\nBody\n")
        #expect(session.baseline == "Body\n")
        #expect(!session.isDirty)
        session.flush()
        await expectNoSave(recorder, clock)
    }

    @Test func theFirstSaveAfterAnEditCarriesIt() async {
        let (session, buffer) = makePrepared("Body\n")
        type(session, buffer, "more")
        session.flush()
        await settle()
        #expect(recorder.saves.map(\.text) == ["id: 1\nBody\nmore"])
        _ = clock
    }

    @Test func aChangeFromDiskWithoutUnsavedTextIsPrepared() async {
        let (session, buffer) = makePrepared("Body\n")
        #expect(session.externalChange("Other\n") != .unchanged)
        #expect(buffer.text == "id: 1\nOther\n")
        #expect(session.baseline == "Other\n")
        #expect(!session.isDirty)
        // The same file again, and a file that already has what the editor shows: nothing new.
        #expect(session.externalChange("Other\n") == .unchanged)
        #expect(session.externalChange("id: 1\nOther\n") == .unchanged)
        #expect(buffer.text == "id: 1\nOther\n")
        recorder.events.removeAll { if case .externalChangeMerged = $0 { return true } else { return false } }
        await expectNoSave(recorder, clock)
    }

    @Test func openingAnotherTextPreparesIt() async {
        let (session, buffer) = makePrepared("Body\n")
        session.open(text: "Next\n")
        #expect(buffer.text == "id: 1\nNext\n")
        #expect(session.baseline == "Next\n")
        #expect(!session.isDirty)
        await expectNoSave(recorder, clock)
    }

    @Test func takingTheDiskInAConflictPreparesIt() {
        let (session, buffer) = makePrepared("Body\n")
        type(session, buffer, "mine")
        guard case .conflict = session.externalChange("Theirs\n") else {
            Issue.record("no conflict")
            return
        }
        session.resolveConflict(.useDisk)
        #expect(buffer.text == "id: 1\nTheirs\n")
        #expect(!session.isDirty)
    }

    @Test func preparingAgainOnlyWhileNothingIsUnsaved() async {
        var line = "id: 1\n"
        let clock = ManualClock()
        let session = EditorSession(text: "Body\n", clock: clock, prepare: { line + $0 })
        let buffer = StringBuffer()
        let recorder = Recorder()
        session.onEvent = { recorder.events.append($0) }
        session.attach(buffer)
        line = "id: 2\n"
        session.prepareAgain()
        #expect(buffer.text == "id: 2\nBody\n")
        #expect(!session.isDirty)
        await expectNoSave(recorder, clock)
        type(session, buffer, "x")
        line = "id: 3\n"
        session.prepareAgain()
        #expect(buffer.text == "id: 2\nBody\nx")
    }
}
