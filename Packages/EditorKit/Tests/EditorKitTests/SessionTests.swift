import Foundation
import Testing

@testable import EditorKit

@MainActor
final class StringBuffer: EditorBuffer {
    var text: String
    var replaced: [(NSRange, String)] = []
    var loaded: [String] = []

    init(_ text: String = "") { self.text = text }

    func replace(_ range: NSRange, with replacement: String) {
        replaced.append((range, replacement))
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) {
        loaded.append(text)
        self.text = text
    }
}

@MainActor
final class Recorder {
    var events: [EditorEvent] = []
    var saves: [SaveRequest] {
        events.compactMap {
            if case .saveRequested(let request) = $0 { return request }
            return nil
        }
    }
}

// swiftlint:disable large_tuple
@MainActor
func makeSession(
    _ text: String = "hello", delay: Duration = .seconds(1), maxDelay: Duration = .seconds(10)
) -> (EditorSession, StringBuffer, Recorder, ManualClock) {
    let clock = ManualClock()
    let session = EditorSession(text: text, autosaveDelay: delay, maxDelay: maxDelay, clock: clock)
    let buffer = StringBuffer()
    let recorder = Recorder()
    session.onEvent = { recorder.events.append($0) }
    session.attach(buffer)
    return (session, buffer, recorder, clock)
}
// swiftlint:enable large_tuple

@MainActor
func type(_ session: EditorSession, _ buffer: StringBuffer, _ added: String) {
    buffer.text += added
    session.userDidEdit()
}

@MainActor @Suite struct AutosaveTests {
    @Test func attachLoadsTheInitialText() {
        let (session, buffer, _, _) = makeSession("# Title")
        #expect(buffer.text == "# Title")
        #expect(buffer.loaded == ["# Title"])
        #expect(!session.isDirty)
    }

    @Test func anEditMakesTheSessionDirtyAndSavesAfterTheDelay() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "!")
        #expect(session.isDirty)
        #expect(recorder.events == [.dirtyChanged(true)])
        await waitForSleepers(clock, count: 2)
        clock.advance(by: .milliseconds(999))
        await settle()
        #expect(recorder.saves.isEmpty)
        clock.advance(by: .milliseconds(1))
        await settle()
        #expect(recorder.saves.count == 1)
        #expect(recorder.saves.first?.text == "hello!")
        #expect(recorder.saves.first?.reason == .autosave)
    }

    @Test func aDirectWriteOfTheCurrentTextCancelsTheAutosave() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "!")
        await waitForSleepers(clock, count: 2)
        session.didWriteDirectly("hello!")
        #expect(!session.isDirty)
        #expect(session.baseline == "hello!")
        clock.advance(by: .seconds(20))
        await settle()
        #expect(recorder.saves.isEmpty)
    }

    @Test func aDirectWriteOfOlderTextChangesNothing() {
        let (session, buffer, _, _) = makeSession()
        type(session, buffer, "!")
        session.didWriteDirectly("hello")
        #expect(session.isDirty)
    }

    @Test func everyEditRestartsTheDelay() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "a")
        await waitForSleepers(clock, count: 2)
        clock.advance(by: .milliseconds(800))
        type(session, buffer, "b")
        await settle()
        clock.advance(by: .milliseconds(800))
        await settle()
        #expect(recorder.saves.isEmpty)
        clock.advance(by: .milliseconds(200))
        await settle()
        #expect(recorder.saves.map(\.text) == ["helloab"])
    }

    @Test func keepsSavingWhileTheUserTypesWithoutAPause() async {
        let (session, buffer, recorder, clock) = makeSession(maxDelay: .seconds(5))
        type(session, buffer, "a")
        for _ in 0..<7 {
            await settle()
            clock.advance(by: .milliseconds(900))
            type(session, buffer, "x")
        }
        await settle()
        // 6.3 s without a pause: the maximum wait of 5 s has saved once.
        #expect(recorder.saves.count == 1)
    }

    @Test func flushSavesAtOnce() async {
        let (session, buffer, recorder, _) = makeSession()
        type(session, buffer, "!")
        session.flush()
        #expect(recorder.saves.map(\.reason) == [.flush])
        #expect(recorder.saves.first?.text == "hello!")
    }

    @Test func flushWithoutChangesDoesNothing() {
        let (session, _, recorder, _) = makeSession()
        session.flush()
        #expect(recorder.saves.isEmpty)
    }

    @Test func didSaveClearsTheDirtyFlag() async {
        let (session, buffer, recorder, _) = makeSession()
        type(session, buffer, "!")
        session.flush()
        guard let request = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        session.didSave(request)
        #expect(!session.isDirty)
        #expect(session.baseline == "hello!")
        #expect(recorder.events.last == .dirtyChanged(false))
    }

    @Test func anEditDuringTheWriteStaysDirtyAndIsSavedAgain() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "1")
        session.flush()
        guard let first = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        type(session, buffer, "2")
        session.didSave(first)
        #expect(session.isDirty)
        #expect(session.baseline == "hello1")
        await waitForSleepers(clock, count: 1)
        clock.advance(by: .seconds(1))
        await settle()
        #expect(recorder.saves.map(\.text) == ["hello1", "hello12"])
    }

    @Test func aFlushDuringAWriteWaitsForIt() async {
        let (session, buffer, recorder, _) = makeSession()
        type(session, buffer, "1")
        session.flush()
        type(session, buffer, "2")
        session.flush()
        #expect(recorder.saves.count == 1)
        guard let first = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        session.didSave(first)
        #expect(recorder.saves.map(\.text) == ["hello1", "hello12"])
    }

    @Test func aFailedSaveIsTriedAgain() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "!")
        session.flush()
        guard let request = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        session.saveFailed(request)
        #expect(session.isDirty)
        await waitForSleepers(clock, count: 1)
        clock.advance(by: .seconds(1))
        await settle()
        #expect(recorder.saves.count == 2)
    }

    @Test func theMaximumWaitStartsAgainForEditsMadeDuringAWrite() async {
        let (session, buffer, recorder, clock) = makeSession(maxDelay: .seconds(5))
        type(session, buffer, "a")
        session.flush()
        guard let first = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        type(session, buffer, "b")
        session.didSave(first)
        // Typing goes on without a pause of the length of the debounce.
        for _ in 0..<8 {
            await settle()
            clock.advance(by: .milliseconds(800))
            type(session, buffer, "x")
        }
        await settle()
        #expect(recorder.saves.count == 2)
    }

    @Test func aWriteForAnEarlierNoteIsIgnored() async {
        let (session, buffer, recorder, _) = makeSession("A")
        type(session, buffer, "!")
        session.flush()
        guard let request = recorder.saves.first else {
            Issue.record("no save")
            return
        }
        session.open(text: "B")
        type(session, buffer, "?")
        session.didSave(request)
        #expect(session.baseline == "B")
        #expect(session.isDirty)
        session.saveFailed(request)
        #expect(session.baseline == "B")
        // B has no unsaved-write state of A: its own save goes out.
        session.flush()
        #expect(recorder.saves.map(\.text) == ["A!", "B?"])
    }

    @Test func aNewBufferGetsTheCurrentText() {
        let (session, buffer, _, _) = makeSession("start")
        type(session, buffer, " more")
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "start more")
    }

    @Test func aBufferThatIsNotAttachedAnyMoreDoesNotDetachTheNewOne() {
        let (session, first, _, _) = makeSession("start")
        let second = StringBuffer()
        session.attach(second)
        type(session, second, " more")
        // The old view is torn down after the new one was attached.
        session.detach(first)
        #expect(session.text == "start more")
        let third = StringBuffer()
        session.attach(third)
        #expect(third.text == "start more")
        session.detach(third)
        #expect(session.text == "start more")
    }

    @Test func aDetachedBufferLeavesItsTextToTheNextOne() {
        let (session, buffer, _, _) = makeSession("start")
        type(session, buffer, " more")
        session.detach()
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "start more")
        #expect(session.isDirty)
    }

    @Test func aDetachedSessionStillSavesItsText() async {
        let (session, buffer, recorder, clock) = makeSession("start")
        type(session, buffer, " more")
        session.detach()
        session.flush()
        #expect(recorder.saves.map(\.text) == ["start more"])
        guard let request = recorder.saves.first else { return }
        session.didSave(request)
        #expect(!session.isDirty)
        _ = clock
    }

    @Test func autosaveRunsOutWithoutAViewAndAttachingWaitsAgain() async {
        let (session, buffer, recorder, clock) = makeSession("start")
        type(session, buffer, "1")
        // The pause and the longest wait are both asleep on the clock before time moves.
        await yieldUntil("the timers never slept") { clock.sleeperCount == 2 }
        session.detach()
        clock.advance(by: .seconds(1))
        await yieldUntil("the autosave never asked for a save") { recorder.saves.count == 1 }
        #expect(recorder.saves.map(\.text) == ["start1"])
        guard let first = recorder.saves.first else { return }
        session.saveFailed(first)
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "start1")
        // The save that failed is tried again after a new pause: the new timers are asleep before time moves.
        await yieldUntil("the timers never slept again") { clock.sleeperCount == 2 }
        clock.advance(by: .seconds(1))
        await yieldUntil("the retry never asked for a save") { recorder.saves.count == 2 }
        #expect(recorder.saves.count == 2)
    }

    @Test func anExternalChangeWithoutAViewIsShownByTheNextOne() {
        let (session, _, _, _) = makeSession("original")
        session.detach()
        let result = session.externalChange("new disk")
        guard case .merged = result else {
            Issue.record("not merged: \(result)")
            return
        }
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "new disk")
        #expect(!session.isDirty)
    }

    @Test func anExternalChangeBeforeTheFirstViewIsShownByIt() {
        let session = EditorSession(text: "old", clock: ManualClock())
        guard case .merged = session.externalChange("new") else {
            Issue.record("not merged")
            return
        }
        let first = StringBuffer()
        session.attach(first)
        #expect(first.text == "new")
        #expect(session.baseline == "new")
        #expect(!session.isDirty)
    }

    @Test func aConflictResolvedWithoutAViewGivesTheDiskTextToTheNextOne() {
        let (session, buffer, _, _) = makeSession("base")
        type(session, buffer, " local")
        session.detach()
        session.externalChange("base disk")
        session.resolveConflict(.useDisk)
        let replacement = StringBuffer()
        session.attach(replacement)
        #expect(replacement.text == "base disk")
    }

    @Test func openingOtherTextResetsEverything() async {
        let (session, buffer, recorder, clock) = makeSession()
        type(session, buffer, "!")
        session.open(text: "other")
        #expect(!session.isDirty)
        #expect(buffer.text == "other")
        await settle()
        clock.advance(by: .seconds(20))
        await settle()
        #expect(recorder.saves.isEmpty)
    }
}

@MainActor @Suite struct ExternalChangeTests {
    @Test func theEchoOfOurOwnWriteIsNothingNew() async {
        let (session, buffer, recorder, _) = makeSession()
        type(session, buffer, "!")
        session.flush()
        #expect(session.externalChange("hello!") == .unchanged)
        #expect(buffer.replaced.isEmpty)
        #expect(recorder.saves.count == 1)
    }

    @Test func theSameTextAsBeforeIsNothingNew() {
        let (session, buffer, _, _) = makeSession()
        #expect(session.externalChange("hello") == .unchanged)
        #expect(buffer.replaced.isEmpty)
    }

    @Test func aCleanBufferTakesTheNewText() {
        let (session, buffer, recorder, _) = makeSession("line 1\nline 2\nline 3")
        let result = session.externalChange("line 1\nline two\nline 3")
        #expect(buffer.text == "line 1\nline two\nline 3")
        // Only the part that differs is replaced, so the caret and the scroll position stay.
        #expect(buffer.replaced.count == 1)
        #expect(buffer.replaced.first?.0 == NSRange(location: 12, length: 1))
        #expect(buffer.replaced.first?.1 == "two")
        guard case .merged(let diff) = result else {
            Issue.record("not merged: \(result)")
            return
        }
        #expect(diff.replacement == "two")
        #expect(recorder.events.contains(.externalChangeMerged(diff)))
        #expect(session.baseline == "line 1\nline two\nline 3")
        #expect(!session.isDirty)
    }

    @Test func aMergedChangeIsNotAnEditOfTheUser() async {
        let (session, _, recorder, clock) = makeSession()
        session.externalChange("changed")
        await settle()
        clock.advance(by: .seconds(30))
        await settle()
        #expect(recorder.saves.isEmpty)
    }

    @Test func unsavedChangesAndANewDiskTextAreAConflict() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        let result = session.externalChange("base disk")
        let expected = ExternalConflict(base: "base", local: "base local", disk: "base disk")
        #expect(result == .conflict(expected))
        #expect(session.conflict == expected)
        #expect(recorder.events.contains(.conflictDetected(expected)))
        // Nothing was changed in the buffer.
        #expect(buffer.text == "base local")
        #expect(buffer.replaced.isEmpty)
    }

    @Test func noAutosaveWhileAConflictIsOpen() async {
        let (session, buffer, recorder, clock) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base disk")
        type(session, buffer, "!")
        await settle()
        clock.advance(by: .seconds(30))
        await settle()
        session.flush()
        #expect(recorder.saves.isEmpty)
    }

    @Test func theDiskMayAlreadyHaveTheLocalText() {
        let (session, buffer, _, _) = makeSession("base")
        type(session, buffer, " same")
        #expect(session.externalChange("base same") == .unchanged)
        #expect(!session.isDirty)
        #expect(session.conflict == nil)
    }

    @Test func aConflictEndsWhenTheDiskGetsTheLocalText() async {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base disk")
        #expect(session.conflict != nil)
        #expect(session.externalChange("base local") == .unchanged)
        #expect(session.conflict == nil)
        #expect(!session.isDirty)
        type(session, buffer, "!")
        session.flush()
        #expect(recorder.saves.map(\.text) == ["base local!"])
    }

    @Test func aConflictEndsWhenTheDiskGoesBackToTheBase() async {
        let (session, buffer, recorder, clock) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base disk")
        #expect(session.externalChange("base") == .unchanged)
        #expect(session.conflict == nil)
        await waitForSleepers(clock, count: 1)
        clock.advance(by: .seconds(1))
        await settle()
        #expect(recorder.saves.map(\.text) == ["base local"])
    }

    @Test func aNewerDiskTextReplacesTheOneInTheConflict() {
        let (session, buffer, _, _) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base one")
        let result = session.externalChange("base two")
        #expect(result == .conflict(ExternalConflict(base: "base", local: "base local", disk: "base two")))
        session.resolveConflict(.useDisk)
        #expect(buffer.text == "base two")
    }

    @Test func keepingTheLocalTextSavesItOverTheDisk() async {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base disk")
        session.resolveConflict(.keepLocal)
        #expect(session.conflict == nil)
        #expect(session.baseline == "base disk")
        session.flush()
        #expect(recorder.saves.map(\.text) == ["base local"])
        #expect(buffer.text == "base local")
    }

    @Test func takingTheDiskTextReplacesTheBuffer() {
        let (session, buffer, _, _) = makeSession("base")
        type(session, buffer, " local")
        session.externalChange("base disk")
        session.resolveConflict(.useDisk)
        #expect(buffer.text == "base disk")
        #expect(!session.isDirty)
        #expect(session.conflict == nil)
        #expect(session.baseline == "base disk")
    }

    /// NFC and NFD are different texts (docs/03): a change of only the form is taken over too.
    @Test func aChangeOfOnlyTheFormOfCharactersReachesTheBuffer() {
        let (session, buffer, recorder, _) = makeSession("caf\u{E9}")
        session.externalChange("cafe\u{301}")
        #expect(Array(buffer.text.unicodeScalars) == Array("cafe\u{301}".unicodeScalars))
        session.userDidEdit()
        session.flush()
        #expect(recorder.saves.allSatisfy { Array($0.text.unicodeScalars) == Array("cafe\u{301}".unicodeScalars) })
    }

    @Test func takingTheDiskTextTakesItsFormOfCharactersToo() {
        let (session, buffer, _, _) = makeSession("caf")
        type(session, buffer, "\u{E9}")
        session.externalChange("cafe\u{301}")
        #expect(session.conflict != nil)
        session.resolveConflict(.useDisk)
        #expect(Array(buffer.text.unicodeScalars) == Array("cafe\u{301}".unicodeScalars))
    }

    @Test func aSecondChangeWhileTheFirstWriteIsInFlightIsAConflictOnlyWhenDifferent() {
        let (session, buffer, recorder, _) = makeSession("base")
        type(session, buffer, "!")
        session.flush()
        #expect(session.externalChange("base!") == .unchanged)
        #expect(recorder.saves.count == 1)
    }
}

@Suite struct TextDiffTests {
    @Test(arguments: [
        ("abc", "abc", nil as TextDiff?),
        ("abc", "abXc", TextDiff(range: NSRange(location: 2, length: 0), replacement: "X")),
        ("abc", "ac", TextDiff(range: NSRange(location: 1, length: 1), replacement: "")),
        ("abc", "xyz", TextDiff(range: NSRange(location: 0, length: 3), replacement: "xyz")),
        ("", "abc", TextDiff(range: NSRange(location: 0, length: 0), replacement: "abc")),
        ("abc", "", TextDiff(range: NSRange(location: 0, length: 3), replacement: "")),
        ("aaa", "aaaa", TextDiff(range: NSRange(location: 3, length: 0), replacement: "a")),
    ])
    func smallestReplacement(old: String, new: String, expected: TextDiff?) {
        #expect(TextDiff.between(old, new) == expected)
    }

    @Test func doesNotSplitASurrogatePair() {
        // 🚲 and 🚳 share the lead surrogate; the replacement has to cover both units.
        let diff = TextDiff.between("a🚲b", "a🚳b")
        #expect(diff == TextDiff(range: NSRange(location: 1, length: 2), replacement: "🚳"))
        let applied = ("a🚲b" as NSString).replacingCharacters(
            in: diff?.range ?? NSRange(), with: diff?.replacement ?? "")
        #expect(applied == "a🚳b")
    }

    @Test func mapsPositions() throws {
        let diff = try #require(TextDiff.between("hello world", "hello brave world"))
        #expect(diff.map(3) == 3)
        #expect(diff.map(6) == 6)
        #expect(diff.map(8) == 14)
        #expect(diff.map(11) == 17)
    }

    @Test func aRoundTripAlwaysGivesTheNewText() {
        let pairs = [("one\ntwo\nthree", "one\n2\nthree\nfour"), ("žluťoučký", "kůň žluťoučký"), ("a", "b"), ("", "")]
        for (old, new) in pairs {
            guard let diff = TextDiff.between(old, new) else {
                #expect(old == new)
                continue
            }
            #expect((old as NSString).replacingCharacters(in: diff.range, with: diff.replacement) == new)
        }
    }
}
