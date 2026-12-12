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

/// What `docs/01` says the app stores for a note it writes as a whole: UTF-8 without a BOM, `\n`, one final newline.
func storedNormalized(_ data: Data) -> Data {
    Data(NoteText.normalized(NoteText.decode(data) ?? "").utf8)
}

/// The bytes of a note are the bytes the other editor wrote, except what the app was asked to change (issue 182).
///
/// Two kinds of write exist, and the tests tell them apart on purpose:
/// - writes that change only the bytes they mean to (rewriting links after a rename, linking a mention);
/// - writes of a whole note as the app stores notes (the editor, the edits of views): line endings, BOM and the end of
///   the file are normalized, which docs/01 and `ViewEditor` document. Those tests pin the documented result.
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
        let text = String(bytes: fixture.bytes, encoding: .utf8) ?? ""
        let harness = try await Harness(["Note.md": text])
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
        // KNOWN-ISSUE(number pending, filed by the orchestrator): the action reads the note with `Vault.readNote`,
        // which drops the BOM, and writes that text back, so a note with a BOM loses it. Links, mentions and the
        // other writers keep it.
        withKnownIssue("the BOM of the note is dropped", isIntermittent: false) {
            #expect(after == expected)
        } when: {
            fixture.bom
        }
        if !fixture.bom { #expect(after == expected) }
        // Whatever happens to the BOM, nothing else changes.
        let withoutBOM = { (data: Data) in data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data }
        #expect(withoutBOM(after) == withoutBOM(expected))
    }

    // MARK: - Writes of a whole note: stored the way the app stores notes

    /// A task completed in a view, a block of a note or a widget, in a note that is not open (`ViewEditor`).
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aTaskCompletedInAClosedNoteChangesItsLineAndStoresTheNoteNormalized(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        #expect(
            try session.toggleTask(
                inNote: "Note.md", line: NoteFixture.taskLine, source: NoteFixture.taskSource, now: today))

        let changed = replacingOnce(
            fixture.bytes, NoteFixture.taskSource, with: "- [x] Call @2026-12-24 #home done:2026-12-11")
        let after = try folder.read("Note.md")
        #expect(after == storedNormalized(changed))
        assertNormalized(after)
        // Nothing but the task line differs once the documented normalization is taken out.
        #expect(storedNormalized(after) == after)
    }

    /// The same task in the note that is open: the editor takes the change and saves it as it saves everything.
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aTaskCompletedInTheOpenNoteIsSavedNormalized(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, _) = try #require(await openForEditing(session, "Note.md"))
        #expect(
            try session.toggleTask(
                inNote: "Note.md", line: NoteFixture.taskLine, source: NoteFixture.taskSource, now: today))
        note.editor.userDidEdit()
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let changed = replacingOnce(
            fixture.bytes, NoteFixture.taskSource, with: "- [x] Call @2026-12-24 #home done:2026-12-11")
        let after = try folder.read("Note.md")
        #expect(after == storedNormalized(changed))
        assertNormalized(after)
    }

    /// A property edited in a table view (`ViewEditor`, docs/18).
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func aPropertySetInAViewChangesItsLineAndStoresTheNoteNormalized(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let vault = try Vault.open(at: folder.url)
        let edit = ViewEdit.setProperty(notePath: "Note.md", key: "zeta", value: .number(2), expected: .any)
        #expect(try ViewEditor(vault: vault).apply(edit))

        // `tags`, the comment and the order of the keys stay, only the value of `zeta` changes.
        let changed = replacingOnce(fixture.bytes, "zeta: 1", with: "zeta: 2")
        let after = try folder.read("Note.md")
        #expect(after == storedNormalized(changed))
        assertNormalized(after)
    }

    /// The user types one character: the whole note is saved the way the app stores notes.
    @Test(.timeLimit(.minutes(1)), arguments: NoteFixture.all)
    func typingInTheEditorSavesTheNoteNormalized(_ fixture: NoteFixture) async throws {
        let folder = try folder(with: fixture)
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Note.md"))
        buffer.type("X", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let after = try folder.read("Note.md")
        #expect(after == storedNormalized(fixture.bytes + Data("X".utf8)))
        assertNormalized(after)
    }

    /// The documented storage format, checked without the helper that builds the expectation.
    private func assertNormalized(_ data: Data, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!data.starts(with: [0xEF, 0xBB, 0xBF]), "no BOM", sourceLocation: sourceLocation)
        #expect(!data.contains(0x0D), "no CR", sourceLocation: sourceLocation)
        #expect(data.last == 0x0A, "ends with a newline", sourceLocation: sourceLocation)
        #expect(data.suffix(2) != Data([0x0A, 0x0A]), "and only one", sourceLocation: sourceLocation)
    }
}
