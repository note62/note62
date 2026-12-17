import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A text view stand-in with a selection.
@MainActor
private final class SelectionBuffer: EditorBuffer {
    var text = ""
    var selection: NSRange?

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func currentSelection() -> NSRange? { selection }
}

/// 2026-12-11 12:00 in the time zone of the test machine.
private let today: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

private func disk(_ folder: TempFolder, _ path: String) throws -> String {
    try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
}

@MainActor @Suite struct CaptureDeskTargetTests {
    @Test func theTargetIsCaptureUntilTheUserChoosesTodaysNote() throws {
        let defaults = try #require(UserDefaults(suiteName: "CaptureDeskTargetTests"))
        defaults.removePersistentDomain(forName: "CaptureDeskTargetTests")
        #expect(CaptureDesk.storedTarget(defaults) == .capture)
        defaults.set("dailyNote", forKey: CaptureDesk.targetKey)
        #expect(CaptureDesk.storedTarget(defaults) == .dailyNote)
        defaults.set("nonsense", forKey: CaptureDesk.targetKey)
        #expect(CaptureDesk.storedTarget(defaults) == .capture)
        defaults.removePersistentDomain(forName: "CaptureDeskTargetTests")
    }

    @Test func theTitleOfAMovedNoteIsItsFirstLine() {
        #expect(CaptureDesk.newNoteTitle(from: "\n## Plan: trip\nmore", fallback: "Untitled") == "Plan trip")
        #expect(CaptureDesk.newNoteTitle(from: "  \n", fallback: "Untitled") == "Untitled")
    }

    @Test func relativeLinksStillPointToTheSameFileAfterTheMove() {
        let text =
            "[a](Plan.md) ![i](../img/a.png#x) [w](https://x.org/a) [h](#top) [r](/Abs.md) [[Wiki]] [o](../../out.md)"
        let moved = CaptureDesk.rebasingRelativeLinks(in: text, from: "Journal/2026-12-17.md", to: "Inbox/New.md")
        #expect(
            moved
                == "[a](../Journal/Plan.md) ![i](../img/a.png#x) [w](https://x.org/a) [h](#top) [r](/Abs.md) [[Wiki]] [o](../../out.md)"
        )
        // The same folder, and a note in the root: nothing or the plain path.
        #expect(CaptureDesk.rebasingRelativeLinks(in: "[a](B.md)", from: "Inbox/X.md", to: "Inbox/Y.md") == "[a](B.md)")
        #expect(CaptureDesk.rebasingRelativeLinks(in: "[a](B.md)", from: "X.md", to: "Inbox/Y.md") == "[a](../B.md)")
        #expect(CaptureDesk.rebasingRelativeLinks(in: "[a](B.md)", from: "Inbox/X.md", to: "Y.md") == "[a](Inbox/B.md)")
    }

    @Test func angleBracketsSpacesAndTitlesSurviveTheRewrite() {
        let text = "[a](<Plan.md>) [b](<My Plan.md#x> \"T\") [c](Plan.md 'T') [d](<https://x.org/a b>)"
        let moved = CaptureDesk.rebasingRelativeLinks(in: text, from: "Journal/X.md", to: "Inbox/Y.md")
        #expect(
            moved
                == "[a](<../Journal/Plan.md>) [b](<../Journal/My Plan.md#x> \"T\") [c](../Journal/Plan.md 'T') [d](<https://x.org/a b>)"
        )
    }

    @Test func referenceDefinitionsAreRewrittenToo() {
        let text = "[a][plan] ![i][img]\n\n[plan]: Plan.md\n[img]: <../img/a b.png> \"T\"\n[web]: https://x.org"
        let moved = CaptureDesk.rebasingRelativeLinks(in: text, from: "Journal/X.md", to: "Inbox/Y.md")
        #expect(
            moved
                == "[a][plan] ![i][img]\n\n[plan]: ../Journal/Plan.md\n[img]: <../img/a b.png> \"T\"\n[web]: https://x.org"
        )
    }

    @Test func aDailyNoteThatCannotBeMadeIsAFailureNotAnotherTarget() async throws {
        let folder = try TempFolder()
        // A file where the Journal folder should be: today's note cannot be written.
        try folder.write("Journal", "not a folder")
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.self) { try await session.deskNotePath(for: .dailyNote) }
        let model = CaptureDeskModel()
        await model.load(from: session, target: .dailyNote)
        guard case .failed = model.state else { throw CancellationError() }
        #expect(!folder.exists("Inbox/Capture.md"))
    }

    @Test func codeAndEscapedBracketsAreNotRewritten() {
        let text = "`[a](Plan.md)` and \\[b](Plan.md) and\n```\n[c](Plan.md)\n```\n[d](Plan.md)"
        let moved = CaptureDesk.rebasingRelativeLinks(in: text, from: "Journal/X.md", to: "Inbox/Y.md")
        #expect(moved == "`[a](Plan.md)` and \\[b](Plan.md) and\n```\n[c](Plan.md)\n```\n[d](../Journal/Plan.md)")
    }

    @Test func theDeskShowsTheNoteItWasLoadedWith() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        let model = CaptureDeskModel()
        #expect(model.shownPath == nil)
        await model.load(from: session, target: .dailyNote)
        // The clock moves on: the desk still shows the note of the day it was opened.
        session.now = { today.addingTimeInterval(86_400) }
        #expect(model.shownPath == "Journal/2026-12-11.md")
    }

    @Test func whiteSpaceIsNotShared() {
        #expect(!CaptureDesk.canShare(" \n\t"))
        #expect(CaptureDesk.canShare("a"))
    }

    @Test func todaysNoteIsTheTargetWhenChosen() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        #expect(try await session.deskNotePath(for: .capture) == "Inbox/Capture.md")
        #expect(try await session.deskNotePath(for: .dailyNote) == "Journal/2026-12-11.md")
        let model = CaptureDeskModel()
        await model.load(from: session, target: .dailyNote)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        #expect(note.path == "Journal/2026-12-11.md")
    }

    @Test func withoutDailyNotesTheTargetFallsBackToCapture() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(try await session.deskNotePath(for: .dailyNote) == "Inbox/Capture.md")
        #expect(!folder.exists("Journal"))
    }

    @Test func theSelectionMovesToANewNoteInTheInbox() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "keep\nIdea one\nsecond line\nafter")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        let buffer = SelectionBuffer()
        note.editor.attach(buffer)
        buffer.load(note.text)
        let selected = "Idea one\nsecond line\n"
        buffer.selection = (note.text as NSString).range(of: selected)
        let path = await model.moveSelectionToNewNote(fallbackTitle: "Untitled")
        #expect(path == "Inbox/Idea one.md")
        #expect(try disk(folder, "Inbox/Idea one.md").hasPrefix("Idea one\nsecond line"))
        #expect(buffer.text == "keep\nafter")
    }

    @Test func nothingMovesWithoutASelectionOrWhenTheTextChangedMeanwhile() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "abc")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        let buffer = SelectionBuffer()
        note.editor.attach(buffer)
        buffer.load("abc")
        #expect(await model.moveSelectionToNewNote(fallbackTitle: "Untitled") == nil)
        buffer.selection = NSRange(location: 0, length: 3)
        let range = try #require(note.editor.selectedText()).range
        // The text under the range changed before the removal: it is kept, not cut blindly.
        buffer.load("xyz")
        #expect(!note.editor.removeText(in: range, expecting: "abc"))
        #expect(buffer.text == "xyz")
    }

    @Test func aNoteThatIsNotWrittenIsAtRiskOnQuit() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        #expect(model.notesAtRiskOnQuit().isEmpty)
        await model.load(from: session)
        #expect(model.notesAtRiskOnQuit().isEmpty)
    }
}
