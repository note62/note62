import Foundation
import Testing

@testable import EditorKit

/// The orders in which a write, an edit, a change on disk and a conflict can meet.
@MainActor @Suite struct StateMachineTests {
    @Test func aChangeOnDiskDuringAWriteKeepsTheConflictWhenTheWriteEnds() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        guard case .conflict = session.externalChange("base other") else {
            Issue.record("no conflict")
            return
        }
        session.didSave(request)
        #expect(session.isDirty)
        #expect(session.conflict != nil)
        #expect(session.baseline == "base")
        session.resolveConflict(.keepLocal)
        session.flush()
        #expect(recorder.saves.map(\.text) == ["base local", "base local"])
        guard let second = recorder.saves.last else { return }
        session.didSave(second)
        #expect(!session.isDirty)
        #expect(session.baseline == "base local")
    }

    @Test func aFailedWriteDuringAConflictDoesNotStartTheTimers() async {
        let (session, buffer, recorder, clock) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        session.externalChange("base other")
        session.saveFailed(request)
        await settle()
        clock.advance(by: .seconds(30))
        await settle()
        #expect(recorder.saves.count == 1)
        #expect(session.isDirty)
    }

    @Test func theEchoOfTheWriteDuringTheWriteIsNotAConflict() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.flush()
        guard let request = recorder.saves.first else { return }
        #expect(session.externalChange("base local") == .unchanged)
        #expect(session.conflict == nil)
        session.didSave(request)
        #expect(!session.isDirty)
    }

    @Test func anEditAfterTheConflictAndTheEndOfTheWriteIsKept() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " a")
        session.flush()
        guard let request = recorder.saves.first else { return }
        session.externalChange("base other")
        type(session, buffer, "b")
        session.didSave(request)
        session.resolveConflict(.keepLocal)
        session.flush()
        #expect(recorder.saves.last?.text == "base ab")
    }

    @Test func aConflictSurvivesADetachAndAttach() async {
        let (session, buffer, recorder, clock) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base other")
        session.detach()
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "base local")
        #expect(session.conflict != nil)
        await settle()
        clock.advance(by: .seconds(30))
        await settle()
        session.flush()
        #expect(recorder.saves.isEmpty)
        session.resolveConflict(.keepLocal)
        session.flush()
        #expect(recorder.saves.map(\.text) == ["base local"])
    }

    @Test func openingOtherTextDuringAConflictEndsIt() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base other")
        session.open(text: "next")
        #expect(session.conflict == nil)
        #expect(!session.isDirty)
        type(session, buffer, "!")
        session.flush()
        #expect(recorder.saves.map(\.text) == ["next!"])
    }

    @Test func aMergeDuringAWriteOfCleanTextIsNotPossible() {
        // Nothing unsaved, nothing in flight: a change on disk is merged, and a later write is a plain write.
        let (session, buffer, recorder, _) = makeSession("base")
        #expect(session.externalChange("base disk") != .unchanged)
        #expect(buffer.text == "base disk")
        type(session, buffer, "!")
        session.flush()
        #expect(recorder.saves.map(\.text) == ["base disk!"])
    }
}
