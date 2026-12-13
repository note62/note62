import EditorKit
import Foundation
import TasksKit
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// A note as another Markdown editor may have written it: line endings, a BOM, the end of the file. The same
/// content in every variant, so a test can say exactly which bytes may change.
struct NoteFixture: Sendable, CustomTestStringConvertible {
    enum Ending: Sendable { case oneNewline, none, blankLines }

    let name: String
    let bom: Bool
    /// The line ending after line `index` (the last line has the `ending`).
    let eol: @Sendable (Int) -> String
    let ending: Ending

    var testDescription: String { name }

    static let lines = [
        "---",
        "title: Plan",
        "tags: [b, a]",
        "zeta: 1",
        "# a comment inside the frontmatter",
        "alpha:   2",
        "---",
        "# Heading",
        "",
        "- [ ] Call @2026-12-24 #home",
        "- [ ] Second task",
        "See [[Garden]] and [md](Garden.md)",
        "Garden is mentioned plainly here.",
        "Last line",
    ]

    /// The line of the task `Call`.
    static let taskLine = 9
    static let taskSource = "- [ ] Call @2026-12-24 #home"

    static let all: [NoteFixture] = [
        NoteFixture(name: "LF", bom: false, eol: { _ in "\n" }, ending: .oneNewline),
        NoteFixture(name: "CRLF", bom: false, eol: { _ in "\r\n" }, ending: .oneNewline),
        NoteFixture(name: "BOM and LF", bom: true, eol: { _ in "\n" }, ending: .oneNewline),
        NoteFixture(name: "BOM and CRLF", bom: true, eol: { _ in "\r\n" }, ending: .oneNewline),
        NoteFixture(name: "no newline at the end", bom: false, eol: { _ in "\n" }, ending: .none),
        NoteFixture(name: "blank lines at the end", bom: false, eol: { _ in "\n" }, ending: .blankLines),
        NoteFixture(name: "mixed endings", bom: false, eol: { $0 % 2 == 0 ? "\r\n" : "\n" }, ending: .oneNewline),
    ]

    var bytes: Data {
        var text = bom ? "\u{FEFF}" : ""
        for (index, line) in Self.lines.enumerated() {
            text += line
            if index < Self.lines.count - 1 {
                text += eol(index)
            } else {
                switch ending {
                case .oneNewline: text += eol(index)
                case .none: break
                case .blankLines: text += eol(index) + "\n\n"
                }
            }
        }
        return Data(text.utf8)
    }
}

/// `data` with the one occurrence of `old` replaced; fails the test when `old` is not there exactly once.
func replacingOnce(_ data: Data, _ old: String, with new: String) -> Data {
    let needle = Data(old.utf8)
    guard let range = data.range(of: needle), data.range(of: needle, in: range.upperBound..<data.endIndex) == nil
    else {
        Issue.record("\"\(old)\" is not in the fixture exactly once")
        return data
    }
    var result = data
    result.replaceSubrange(range, with: Data(new.utf8))
    return result
}

extension NoteFixture {
    /// What docs/01 says the app stores when it saves a note that has this form: the BOM and the line endings stay,
    /// only the end of the file is normalized to exactly one line ending (the one the last line had). Built from the
    /// bytes, not with the code under test.
    ///
    /// `ending` is the ending of the last line when that line is new (typed after the end of the note): a new line gets
    /// the ending that most lines of the note have, the first one on a tie.
    func stored(_ changed: Data, ending: String? = nil) -> Data {
        // A note whose last line had no ending keeps it that way (the typed text decides).
        if self.ending == .none { return changed }
        var result = changed
        while let last = result.last, last == 0x0A || last == 0x0D { result.removeLast() }
        result.append(contentsOf: Array((ending ?? eol(Self.lines.count - 1)).utf8))
        return result
    }

    /// The ending of most lines of the note; the ending of the first line on a tie.
    var dominantEnding: String {
        let endings = Self.lines.indices.map { eol($0) }
        let crlf = endings.filter { $0 == "\r\n" }.count
        return crlf > endings.count - crlf || (crlf * 2 == endings.count && endings[0] == "\r\n") ? "\r\n" : "\n"
    }
}

/// The bytes of a note are the bytes the other editor wrote, except what the app was asked to change (issue 182).
///
/// Two kinds of write exist, and the tests tell them apart on purpose:
/// - writes that change only the bytes they mean to (rewriting links after a rename, linking a mention);
/// - writes of a whole note as the app stores notes (the editor, the edits of views): the BOM and the line endings of
///   the note stay (issue 252), the end of the file has exactly one line ending unless the note had none (docs/01 and
///   `ViewEditor`). Those tests pin the documented result.
@MainActor
@Suite struct ByteFidelityTests {
    private let today: Date = {
        var components = DateComponents(year: 2026, month: 12, day: 11, hour: 12)
        components.calendar = Calendar(identifier: .gregorian)
        return components.date ?? Date()
    }()

    private func folder(with fixture: NoteFixture, extra: [String: String] = [:]) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.writeBytes("Note.md", Array(fixture.bytes))
        try folder.write("Garden.md", "# Garden\n")
        for (path, text) in extra { try folder.write(path, text) }
        return folder
    }

    // MARK: - Writes that change only what they mean to

    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func openingAndClosingANoteChangesNoByte(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        let (note, _) = try #require(await openForEditing(session, "Note.md"))
        #expect(!note.isDirty)
        session.saveOpenNote()
        session.select("Garden.md")
        #expect(await eventually { session.openNote?.path == "Garden.md" })
        session.stop()
        #expect(try folder.read("Note.md") == fixture.bytes)
    }

    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func renamingANoteRewritesOnlyTheLinksToIt(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let preview = try await session.planRefactor(.rename(path: "Garden.md", name: "Orchard"))
        _ = try await session.applyRefactor(preview)

        var expected = replacingOnce(fixture.bytes, "[[Garden]]", with: "[[Orchard]]")
        expected = replacingOnce(expected, "(Garden.md)", with: "(Orchard.md)")
        #expect(try folder.read("Note.md") == expected)
        #expect(folder.exists("Orchard.md") && !folder.exists("Garden.md"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func movingANoteRewritesOnlyTheLinksToIt(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        try folder.makeFolder("Sub")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let preview = try await session.planRefactor(.move(path: "Garden.md", folder: "Sub"))
        _ = try await session.applyRefactor(preview)

        // The wiki link finds the note by its name wherever it is; the path of the Markdown link follows the file.
        let expected = replacingOnce(fixture.bytes, "(Garden.md)", with: "(Sub/Garden.md)")
        #expect(try folder.read("Note.md") == expected)
        #expect(folder.exists("Sub/Garden.md"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func linkingAMentionChangesOnlyTheMention(_ fixture: NoteFixture) async throws {
        // A note that already links to the target is not offered as an unlinked mention: the links go elsewhere.
        var original = replacingOnce(fixture.bytes, "[[Garden]]", with: "[[Other]]")
        original = replacingOnce(original, "(Garden.md)", with: "(Other.md)")
        let folder = try folder(with: fixture, extra: ["Other.md": "# Other\n"])
        try folder.writeBytes("Note.md", Array(original))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let result = await session.backlinks(for: "Garden.md")
        let mention = try #require(result.unlinked.first { $0.path == "Note.md" })
        #expect(await session.link(mention, to: "Garden.md"))

        let expected = replacingOnce(original, "Garden is mentioned", with: "[[Garden]] is mentioned")
        #expect(try folder.read("Note.md") == expected)
    }

    /// "Done" on a notification of a task (`TaskNotificationService`): it writes the line and keeps the rest.
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aTaskCompletedFromANotificationChangesOnlyItsLine(_ fixture: NoteFixture) async throws {
        // The bytes go to the disk as they are: a `String` made from them would lose the BOM.
        let harness = try await Harness([:], bytes: ["Note.md": fixture.bytes])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let index = try #require(harness.session.index)
        let note = try #require(try await index.note(atPath: "Note.md"))
        let task = try #require(try await index.tasks(inNote: note.id).first { $0.task.text == "Call" })
        let reply = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: task.id, notePath: "Note.md",
            line: task.line, source: task.task.source)
        await harness.service.perform(reply, in: harness.session)
        #expect(harness.service.lastActionFailure == nil)

        let expected = replacingOnce(
            fixture.bytes, NoteFixture.taskSource, with: "- [x] Call @2026-12-24 #home done:2026-12-11")
        let after = try harness.folder.read("Note.md")
        #expect(after == expected)
    }

    // MARK: - Writes of a whole note: the form of the note stays

    /// A task completed in a view, a block of a note or a widget, in a note that is not open (`ViewEditor`).
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aTaskCompletedInAClosedNoteChangesItsLineAndKeepsTheFormOfTheNote(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        #expect(
            try session.toggleTask(
                inNote: "Note.md", line: NoteFixture.taskLine, source: NoteFixture.taskSource, now: today))

        let changed = replacingOnce(
            fixture.bytes, NoteFixture.taskSource, with: "- [x] Call @2026-12-24 #home done:2026-12-11")
        let after = try folder.read("Note.md")
        #expect(after == fixture.stored(changed))
        assertForm(after, of: fixture)
    }

    /// The same task in the note that is open: the editor takes the change and saves it as it saves everything.
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aTaskCompletedInTheOpenNoteIsSavedInItsForm(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, _) = try #require(await openLikeTheApp(session, "Note.md"))
        #expect(
            try session.toggleTask(
                inNote: "Note.md", line: NoteFixture.taskLine, source: NoteFixture.taskSource, now: today))
        // The toggle marked the note unsaved by itself (no help from the test), then the user saves it.
        #expect(note.status == .unsaved)
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let changed = replacingOnce(
            fixture.bytes, NoteFixture.taskSource, with: "- [x] Call @2026-12-24 #home done:2026-12-11")
        let after = try folder.read("Note.md")
        #expect(after == fixture.stored(changed))
        assertForm(after, of: fixture)
    }

    /// A property edited in a table view (`ViewEditor`, docs/18).
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aPropertySetInAViewChangesItsLineAndKeepsTheFormOfTheNote(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let vault = try Vault.open(at: folder.url)
        let edit = ViewEdit.setProperty(notePath: "Note.md", key: "zeta", value: .number(2), expected: .any)
        #expect(try ViewEditor(vault: vault).apply(edit))

        // `tags`, the comment and the order of the keys stay, only the value of `zeta` changes.
        let changed = replacingOnce(fixture.bytes, "zeta: 1", with: "zeta: 2")
        let after = try folder.read("Note.md")
        #expect(after == fixture.stored(changed))
        assertForm(after, of: fixture)
    }

    /// The user types one character: the whole note is saved the way the app stores notes.
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func typingInTheEditorSavesTheNoteInItsForm(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Note.md"))
        buffer.type("X", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let after = try folder.read("Note.md")
        // The typed text is a new line at the end of the note (the note ends with a line ending).
        #expect(after == fixture.stored(fixture.bytes + Data("X".utf8), ending: fixture.dominantEnding))
        assertForm(after, of: fixture)
    }

    /// The documented storage format, checked without the helper that builds the expectation: the BOM and the kind of
    /// line endings are the ones of the fixture, and the file ends with one line ending.
    private func assertForm(_ data: Data, of fixture: NoteFixture, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]) == fixture.bom, "the BOM stays", sourceLocation: sourceLocation)
        #expect(
            data.contains(0x0D) == fixture.bytes.contains(0x0D), "CR stays as it was", sourceLocation: sourceLocation)
        #expect(
            (data.last == 0x0A) == (fixture.ending != .none), "the final line ending is as it was",
            sourceLocation: sourceLocation)
        let tail = String(bytes: data.suffix(4), encoding: .utf8) ?? ""
        #expect(
            !tail.hasSuffix("\n\n") && !tail.hasSuffix("\r\n\r\n"), "and only one", sourceLocation: sourceLocation)
    }
}
