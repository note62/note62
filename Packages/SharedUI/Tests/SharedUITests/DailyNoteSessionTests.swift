import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// 2026-12-11 12:00 in the time zone of the test machine.
private let today: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

@MainActor
private func dailySession(_ folder: TempFolder) async throws -> VaultSession {
    let session = try await makeSession(folder)
    session.now = { today }
    return session
}

private func content(_ folder: TempFolder, _ path: String) throws -> String {
    try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
}

/// A text view stand-in that remembers where the caret was put.
@MainActor
final class CaretBuffer: EditorBuffer {
    var text = ""
    var caret: Int?

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func placeCaret(at location: Int) { caret = location }
}

@Suite @MainActor struct DailyNoteSessionTests {
    @Test func theDailyNoteGoesToTheFolderOfTheRoleJournal() async throws {
        let folder = try TempFolder()
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Denik"), withIntermediateDirectories: true)
        let session = try await dailySession(folder)
        try session.vault.setFolderRole(.journal, to: "Denik")
        session.folderRolesDidChange()
        #expect(await session.openDailyNote() == "Denik/2026-12-11.md")
        #expect(!folder.exists("Journal"))
        // The role follows a rename of the folder.
        try session.vault.move(from: "Denik", to: "Deník")
        session.folderRolesDidChange()
        #expect(session.settings.dailyFolder == "Deník")
        session.stop()
    }

    @Test func theDailyNoteFollowsAMoveOfTheJournalFolderWithoutAnyHint() async throws {
        let folder = try TempFolder()
        try folder.write("Denik/2026-12-10.md", "old\n")
        let session = try await dailySession(folder)
        try session.vault.setFolderRole(.journal, to: "Denik")
        session.folderRolesDidChange()
        try session.vault.move(from: "Denik", to: "Deník")
        // No `folderRolesDidChange()`: the next use reads the roles.
        #expect(await session.openDailyNote() == "Deník/2026-12-11.md")
        #expect(await session.openAdjacentDailyNote(-1) == "Deník/2026-12-10.md")
        #expect(!folder.exists("Denik"))
        // A trashed folder takes the role away: the default folder applies again.
        _ = try session.vault.moveToTrash("Deník")
        #expect(session.vault.folderRoles[.journal] == nil)
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md")
        session.stop()
    }

    @Test func aChangeOfTheManifestFromOutsideIsFollowed() async throws {
        let folder = try TempFolder()
        try folder.write("Diary/2026-12-10.md", "old\n")
        let session = try await dailySession(folder)
        let url = folder.url.appendingPathComponent(".note62/vault.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["folderRoles"] = ["journal": "Diary"]
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(await session.openDailyNote() == "Diary/2026-12-11.md")
        object["folderRoles"] = nil
        object["unusedRoles"] = ["journal"]
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(await session.openDailyNote() == nil)
        #expect(session.dailyNoteCommands.isEmpty)
        session.stop()
    }

    @Test func theWatchFollowsAChangeOfTheManifestWithoutAnyEvent() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(!session.dailyNotesEnabled)
        session.startFolderRolesWatch(interval: .milliseconds(30))
        // Another window or device turns the daily notes on again.
        let url = folder.url.appendingPathComponent(".note62/vault.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["unusedRoles"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        for _ in 0..<200 where !session.dailyNotesEnabled { try await Task.sleep(for: .milliseconds(25)) }
        #expect(session.dailyNotesEnabled)
        #expect(session.dailyNoteCommands.count == 3)
        session.stop()
    }

    @Test func aMoveOfTheJournalFolderReachesTheSessionThroughTheEvents() async throws {
        let folder = try TempFolder()
        try folder.write("Denik/2026-12-10.md", "old\n")
        let session = try await dailySession(folder)
        try session.vault.setFolderRole(.journal, to: "Denik")
        session.folderRolesDidChange()
        try session.vault.move(from: "Denik", to: "Deník")
        await session.handle([.subtreeChanged("Denik"), .subtreeChanged("Deník")])
        #expect(session.settings.dailyFolder == "Deník")
        session.stop()
    }

    @Test func theCommandsOfTheDailyNotesAreOfferedOnlyWhileTheyAreOn() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        #expect(session.dailyNoteCommands == [.today, .previousDay, .nextDay])
        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(session.dailyNoteCommands.isEmpty)
        try session.vault.setFolderRole(.journal, unused: false)
        session.folderRolesDidChange()
        #expect(session.dailyNoteCommands.count == 3)
        session.stop()
    }

    @Test func theFoldersOfferedForARoleAreTheOnesThatHoldNotes() throws {
        let folder = try TempFolder()
        for name in ["Inbox", "attachments", "Attachments2", "Build", ".hidden", "Templates"] {
            try FileManager.default.createDirectory(
                at: folder.url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try folder.write("file.md")
        let vault = try Vault.open(at: folder.url, ignore: IgnoreRules(patterns: ["Build"]))
        #expect(RoleFolderChoices.topLevelFolders(of: vault) == ["Attachments2", "Inbox", "Templates"])
    }

    @Test func aVaultWithItsOwnDailyFolderKeepsWorkingAndGetsTheRole() async throws {
        let folder = try TempFolder()
        try folder.write("Diary/2026-12-10.md", "old\n")
        try folder.write(".note62/settings.json", #"{"dailyFolder":"Diary"}"#)
        let session = try await dailySession(folder)
        #expect(session.vault.folderRoles[.journal] == "Diary")
        #expect(await session.openDailyNote() == "Diary/2026-12-11.md")
        session.stop()
    }

    @Test func dontUseSwitchesTheDailyNotesOff() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-10.md", "old\n")
        let session = try await dailySession(folder)
        #expect(session.dailyNotesEnabled)

        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(!session.dailyNotesEnabled)
        #expect(await session.openDailyNote() == nil)
        #expect(await session.openAdjacentDailyNote(-1) == nil)
        #expect(!folder.exists("Journal/2026-12-11.md"))
        #expect(try content(folder, "Journal/2026-12-10.md") == "old\n", "existing files are not touched")

        try session.vault.setFolderRole(.journal, unused: false)
        session.folderRolesDidChange()
        #expect(session.dailyNotesEnabled)
        session.stop()
    }

    @Test func createsTodayWithTheDateAsHeadingAndOpensIt() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        let path = await session.openDailyNote()
        #expect(path == "Journal/2026-12-11.md")
        #expect(try withoutNewID(content(folder, "Journal/2026-12-11.md")) == "# 2026-12-11\n\n")
        #expect(await eventually { session.openNotePath == "Journal/2026-12-11.md" })
        session.stop()
    }

    @Test func newDailyNoteAsksForTheEditorAndTheCaretOnTheThirdLine() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        #expect(session.editorRequestCount == 0)
        _ = await session.openDailyNote()
        #expect(session.editorRequestCount == 1)
        #expect(await eventually { session.openNote != nil && session.pendingCaret == nil })
        let note = try #require(session.openNote)
        let buffer = CaretBuffer()
        note.editor.attach(buffer)
        // The stable ID the new note got comes first (#1028).
        let path = "Journal/2026-12-11.md"
        #expect(withoutNewID(buffer.text) == "# 2026-12-11\n\n")
        #expect(buffer.caret == newIDFrontmatterLength + 14)  // the third, empty line
        session.stop()
    }

    @Test func existingDailyNoteIsOpenedAsBefore() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-11.md", "# 2026-12-11\nWritten\n")
        let session = try await dailySession(folder)
        _ = await session.openDailyNote()
        #expect(session.editorRequestCount == 0)
        #expect(session.pendingCaret == nil)
        #expect(await eventually { session.openNote != nil })
        let buffer = CaretBuffer()
        try #require(session.openNote).editor.attach(buffer)
        #expect(buffer.caret == nil)
        session.stop()
    }

    @Test(arguments: [(true, 1), (false, 0)])
    func todaysNoteThatExistsOpensForWritingWhenAsked(forWriting: Bool, requests: Int) async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-11.md", "# 2026-12-11\nWritten\n")
        let session = try await dailySession(folder)
        session.abilities.writesInToday = true
        _ = await session.openDailyNote(forWriting: forWriting)
        #expect(session.editorRequestCount == requests)
        #expect(await eventually { session.openNote != nil && session.pendingCaret == nil })
        let buffer = CaretBuffer()
        try #require(session.openNote).editor.attach(buffer)
        #expect(buffer.caret == (forWriting ? (buffer.text as NSString).length : nil))
        session.stop()
    }

    @Test func theNoteOfTheDayMadeWhenThePlaceComesBackAsksForNoKeyboard() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        session.abilities.writesInToday = true
        let path = await session.openDailyNote(forWriting: false)
        #expect(path == "Journal/2026-12-11.md")
        #expect(session.editorRequestCount == 0)
        #expect(session.pendingCaret == nil)
        #expect(await eventually { session.openNotePath == path })
        session.stop()
    }

    @Test func anotherDayOpensAsBefore() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-10.md", "# 2026-12-10\n")
        let session = try await dailySession(folder)
        session.abilities.writesInToday = true
        _ = await session.openAdjacentDailyNote(-1)
        #expect(await eventually { session.openNotePath == "Journal/2026-12-10.md" })
        #expect(session.editorRequestCount == 0)
        session.stop()
    }

    @Test func newDailyNoteFromATemplateHasTheCaretWhereTheTemplateSaysAndTheEditorIsAskedFor() async throws {
        let folder = try TempFolder()
        try folder.write(".note62/settings.json", #"{"dailyTemplate": "Daily"}"#)
        try folder.write("Templates/Daily.md", "# {{title}}\n\n## Plan\n{{cursor}}\n\n## Done\n")
        let session = try await dailySession(folder)
        _ = await session.openDailyNote()
        #expect(session.editorRequestCount == 1)
        #expect(await eventually { session.openNote != nil && session.pendingCaret == nil })
        let buffer = CaretBuffer()
        try #require(session.openNote).editor.attach(buffer)
        #expect(buffer.caret == newIDFrontmatterLength + ("# 2026-12-11\n\n## Plan\n" as NSString).length)
        session.stop()
    }

    @Test func newDailyNoteCreatedByACaptureIsNotOpenedAndKeepsTheShortText() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        _ = await session.openDailyNote(reveal: false)
        #expect(session.editorRequestCount == 0)
        #expect(session.pendingCaret == nil)
        #expect(try withoutNewID(content(folder, "Journal/2026-12-11.md")) == "# 2026-12-11\n")
        session.stop()
    }

    @Test func startOfADailyNote() {
        let plain = DailyNoteStart.make(title: "T", template: nil, forWriting: true)
        #expect(plain.text == "# T\n\n")
        #expect(plain.caret == .end)
        #expect(DailyNoteStart.make(title: "T", template: nil, forWriting: false).text == "# T\n")
        let marked = NoteTemplate.render("# T\n{{cursor}}\n", title: "T", date: today, now: today)
        #expect(DailyNoteStart.make(title: "T", template: marked, forWriting: true).caret == .line(DiskLine(1)))
        let unmarked = NoteTemplate.render("# T\nText", title: "T", date: today, now: today)
        let start = DailyNoteStart.make(title: "T", template: unmarked, forWriting: true)
        #expect(start.text == "# T\nText\n")
        #expect(start.caret == .end)
    }

    @Test func existingDailyNoteIsOpenedNotOverwritten() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-11.md", "my text\n")
        let session = try await dailySession(folder)
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md")
        #expect(try content(folder, "Journal/2026-12-11.md") == "my text\n")
        #expect(await eventually { session.openNotePath == "Journal/2026-12-11.md" })
        session.stop()
    }

    @Test func existingFileTheTreeDoesNotKnowYetIsKept() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        try folder.write("Journal/2026-12-11.md", "written meanwhile\n")
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md")
        #expect(try content(folder, "Journal/2026-12-11.md") == "written meanwhile\n")
        session.stop()
    }

    @Test func aLockedDailyNoteIsOpenedNotReplacedByAPlainOne() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-11.md.n62lock", "locked")
        let session = try await dailySession(folder)
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md.n62lock")
        session.stop()
        #expect(
            !FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Journal/2026-12-11.md").path))
    }

    @Test func aLockedDailyNoteTheTreeDoesNotKnowYetIsKept() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        try folder.write("Journal/2026-12-11.md.n62lock", "locked")
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md.n62lock")
        session.stop()
        #expect(
            !FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Journal/2026-12-11.md").path))
    }

    @Test func aNewNoteNeverReplacesAFileThatIsThereAlready() async throws {
        let folder = try TempFolder()
        try folder.write("Sync.md", "mine\n")
        try folder.write("Sync 2.md.n62lock", "locked")
        let vault = try Vault.open(at: folder.url)
        let path = VaultSession.writeNewNote(vault: vault, name: "Sync", folder: "", text: "new", key: nil)
        #expect(path == "Sync 3.md")
        #expect(try content(folder, "Sync.md") == "mine\n")
        #expect(try withoutNewID(content(folder, "Sync 3.md")) == "new\n")
        // Two creators at once get two notes.
        let names = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<6 {
                group.addTask { VaultSession.writeNewNote(vault: vault, name: "Race", folder: "", text: "x", key: nil) }
            }
            var found: [String?] = []
            for await name in group { found.append(name) }
            return found
        }
        #expect(Set(names.compactMap { $0 }).count == 6)
    }

    @Test func newDailyNoteComesFromTheTemplateOfTheSettings() async throws {
        let folder = try TempFolder()
        try folder.write(
            ".note62/settings.json",
            #"{"dailyFolder": "Diary", "dailyFormat": "YYYY/YYYY-MM-DD", "dailyTemplate": "Daily"}"#)
        try folder.write("Templates/Daily.md", "# {{title}}\n[[{{yesterday}}]] [[{{tomorrow}}]]\n{{cursor}}\n")
        let session = try await dailySession(folder)
        let created = await session.openDailyNote()
        #expect(created == "Diary/2026/2026-12-11.md")
        #expect(
            try withoutNewID(content(folder, "Diary/2026/2026-12-11.md"))
                == "# 2026-12-11\n[[2026/2026-12-10]] [[2026/2026-12-12]]\n")
        session.stop()
    }

    @Test func missingTemplateFallsBackToTheHeading() async throws {
        let folder = try TempFolder()
        try folder.write(".note62/settings.json", #"{"dailyTemplate": "Nowhere"}"#)
        let session = try await dailySession(folder)
        #expect(await session.openDailyNote() == "Journal/2026-12-11.md")
        #expect(try withoutNewID(content(folder, "Journal/2026-12-11.md")) == "# 2026-12-11\n\n")
        session.stop()
    }

    @Test func previousAndNextDayFollowTheOpenDailyNote() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-10.md", "d10\n")
        let session = try await dailySession(folder)
        // no daily note is open: the step goes from today
        #expect(await session.openAdjacentDailyNote(-1) == "Journal/2026-12-10.md")
        #expect(await eventually { session.openNotePath == "Journal/2026-12-10.md" })
        #expect(await session.openAdjacentDailyNote(-1) == "Journal/2026-12-09.md")
        #expect(await eventually { session.openNotePath == "Journal/2026-12-09.md" })
        #expect(await session.openAdjacentDailyNote(2) == "Journal/2026-12-11.md")
        #expect(folder.exists("Journal/2026-12-09.md"))
        session.stop()
    }

    @Test func settingsAreReadWhenTheSessionStarts() async throws {
        let folder = try TempFolder()
        try folder.write(".note62/settings.json", #"{"templatesFolder": "Shablony"}"#)
        let session = try await dailySession(folder)
        #expect(session.settings.templatesFolder == "Shablony")
        session.stop()
    }
}

@Suite @MainActor struct TemplateSessionTests {
    @Test func listsTemplatesByName() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/Meeting.md")
        try folder.write("Templates/Sub/Project.md")
        try folder.write("Templates/readme.txt")
        try folder.write("Other/Not a template.md")
        let session = try await dailySession(folder)
        #expect(session.templates.map(\.name) == ["Meeting", "Project"])
        #expect(session.templates.map(\.path) == ["Templates/Meeting.md", "Templates/Sub/Project.md"])
        #expect(session.resolveTemplate("meeting")?.path == "Templates/Meeting.md")
        #expect(session.resolveTemplate("Templates/Sub/Project")?.name == "Project")
        #expect(session.resolveTemplate("Nope") == nil)
        session.stop()
    }

    @Test func newNoteFillsVariablesAndGetsANumberOnCollision() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/Meeting.md", "# {{title}}\nDate: {{date}}\n")
        let session = try await dailySession(folder)
        let first = await session.createNote(fromTemplate: "Templates/Meeting.md", named: "Sync")
        let second = await session.createNote(fromTemplate: "Templates/Meeting.md", named: "Sync")
        #expect(first == "Sync.md")
        #expect(second == "Sync 2.md")
        #expect(try withoutNewID(content(folder, "Sync 2.md")) == "# Sync\nDate: 2026-12-11\n")
        session.stop()
    }

    @Test func folderOfTheTemplateWinsAndIsNotCopiedToTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/Project.md", "---\nfolder: Projects\ntags: [project]\n---\n# {{title}}\n")
        let session = try await dailySession(folder)
        let path = await session.createNote(fromTemplate: "Templates/Project.md", named: "Apollo", in: "Elsewhere")
        #expect(path == "Projects/Apollo.md")
        #expect(try withoutNewID(content(folder, "Projects/Apollo.md")) == "---\ntags: [project]\n---\n# Apollo\n")
        session.stop()
    }

    @Test func templateThatCannotBeReadCreatesNothing() async throws {
        let folder = try TempFolder()
        let session = try await dailySession(folder)
        #expect(await session.createNote(fromTemplate: "Templates/Gone.md", named: "X") == nil)
        #expect(!folder.exists("X.md"))
        session.stop()
    }
}

@Suite @MainActor struct InsertableTemplateTests {
    /// The note after "Insert Template" over the `‸` of `marked` (two of them are a selection), with `‸` at the caret.
    private func insert(_ template: String, into marked: String) async throws -> String {
        let folder = try TempFolder()
        try folder.write("Templates/T.md", template)
        let session = try await makeSession(folder)
        defer { session.stop() }
        let parts = marked.components(separatedBy: "‸")
        let start = (parts[0] as NSString).length
        let length = parts.count > 2 ? (parts[1] as NSString).length : 0
        let text = parts.joined()
        let edit = try #require(
            session.templateEdit(
                at: "Templates/T.md", into: text, over: NSRange(location: start, length: length), noteTitle: "Sync"))
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return result.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "‸")
    }

    @Test func theTextGoesAtTheCaretAndTheCaretToTheMarkOfTheTemplate() async throws {
        #expect(try await insert("# {{title}}\n", into: "a\n‸\nb") == "a\n# Sync‸\nb")
        #expect(try await insert("\n- [ ] {{cursor}} 🚀\nend\n", into: "‸old‸ tail") == "- [ ] ‸ 🚀\nend tail")
        #expect(try await insert("{{title}} {{cursor}}|", into: "čau 👋 ‸") == "čau 👋 Sync ‸|")
    }

    @Test func thePropertiesTheNoteLacksAreAddedAsTheyAreWritten() async throws {
        let template =
            "---\nid: t\nfolder: X\ntags: [meeting]\nstatus: open # for now\nabout: |\n  {{title}}\n---\n{{cursor}}B\n"
        #expect(
            try await insert(template, into: "---\ntags:\n  - mine\n---\n‸")
                == "---\ntags:\n  - mine\n  - meeting\nstatus: open # for now\nabout: |\n  Sync\n---\n‸B")
        #expect(
            try await insert("---\nstatus: open\n---\nB", into: "text ‸")
                == "---\nstatus: open\n---\ntext B‸")
    }

    @Test func theItemsOfAListGoBehindThoseOfTheNoteWithoutDuplicates() async throws {
        let template = "---\ntags: [Work, meeting]\naliases:\n  - Sync\nproject: apollo\n---\nB"
        #expect(
            try await insert(template, into: "---\ntags:\n  - work\naliases: [Daily] # short\nproject: zeus\n---\n‸")
                == "---\ntags:\n  - work\n  - meeting\naliases: [Daily, Sync] # short\nproject: zeus\n---\nB‸")
        #expect(
            try await insert("---\ntags: a, b\n---\n", into: "---\ntags: b c\n---\n‸")
                == "---\ntags: [b, c, a]\n---\n‸")
        #expect(
            try await insert("---\ntags: [a]\n---\nB", into: "---\ntags:\nx: 1\n---\n‸")
                == "---\ntags: [a]\nx: 1\n---\nB‸")
        #expect(
            try await insert("---\nlist: [2, 3]\n---\n", into: "---\nlist:\n- 1\n- 2\n---\n‸")
                == "---\nlist:\n- 1\n- 2\n- 3\n---\n‸")
    }

    @Test func theTextGoesUnderAClosingFenceThatEndsTheNote() async throws {
        #expect(try await insert("Body", into: "---\nstatus: open\n---‸") == "---\nstatus: open\n---\nBody‸")
        #expect(
            try await insert("---\nb: 2\n---\nBody", into: "---\na: 1\n---‸")
                == "---\na: 1\nb: 2\n---\nBody‸")
    }

    @Test func aListThatWouldChangeItsTypesIsLeftAlone() async throws {
        #expect(
            try await insert("---\nvalues: [3]\n---\n", into: "---\nvalues: [\n  1,\n  2\n]\n---\n‸")
                == "---\nvalues: [\n  1,\n  2\n]\n---\n‸")
    }

    @Test func theFolderOfTheTemplateIsNeverCopiedHoweverItsKeyIsWritten() async throws {
        #expect(try await insert("---\n\"folder\": Projects\n---\nB", into: "‸") == "B‸")
    }

    @Test func itemsOfAnotherTypeAreOtherItemsAndAFlowMappingTemplateMergesNothing() async throws {
        #expect(
            try await insert("---\nvalues: [\"1\", 1]\n---\n", into: "---\nvalues: [1]\n---\n‸")
                == "---\nvalues: [1, \"1\"]\n---\n‸")
        #expect(
            try await insert("---\n{tags: [new]}\n---\nB", into: "---\ntags: [old]\n---\n‸")
                == "---\ntags: [old]\n---\nB‸")
    }

    @Test func aCaretInThePropertiesPutsTheTextBehindThem() async throws {
        #expect(
            try await insert("---\nb: 2\n---\nB", into: "---\na‸: 1\n---\nx") == "---\na: 1\nb: 2\n---\nB‸x")
    }

    @Test func propertiesThatCannotBeReadAreLeftAlone() async throws {
        let template = "---\nstatus: open\n---\nB"
        #expect(try await insert(template, into: "---\na: [\n---\n‸") == "---\na: [\n---\nB‸")
        #expect(try await insert(template, into: "---\n{a: 1}\n---\n‸") == "---\n{a: 1}\n---\nB‸")
        #expect(try await insert("---\n{b: 1}\n---\nB", into: "‸") == "B‸")
    }

    @Test func frontmatterIsNotTextWhateverClosesItAndWhateverTheLineEndings() async throws {
        #expect(try await insert("---\ntags: [a]\n...\nBody\n", into: "‸") == "---\ntags: [a]\n---\nBody‸")
        #expect(try await insert("---\r\ntags: [a]\r\n---\r\nBody\r\n", into: "‸") == "---\ntags: [a]\n---\nBody‸")
    }
}
