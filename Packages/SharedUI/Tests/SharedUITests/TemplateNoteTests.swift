import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// New notes from templates and the previous and next day, as the apps offer them (#1144).
@MainActor
@Suite struct TemplateNoteTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
            workspaceStore: nil, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    @Test func theTemplatesAreTheNotesOfTheTemplatesFolderByName() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.templates.isEmpty)

        let templates = session.settings.templatesFolder
        try folder.write("\(templates)/Sub/Beta.md", "b\n")
        try folder.write("\(templates)/Alpha.md", "a\n")
        try folder.write("\(templates)/Flow.mermaid", "graph TD\n")
        await session.handle([.changed("\(templates)/Sub/Beta.md"), .changed("\(templates)/Alpha.md")])
        #expect(session.templates.map(\.name) == ["Alpha", "Beta"])
    }

    @Test func theNoteGoesToTheFolderOfTheTemplateOtherwiseToTheOpenOne() async throws {
        let folder = try TempFolder()
        try folder.write("Work/C.md", "# C\n")
        try folder.write("T/Plain.md", "# {{title}}\n")
        try folder.write("T/Meeting.md", "---\nfolder: Meetings\n---\n# {{title}}\n")
        let session = try await session(folder)
        defer { session.stop() }

        let plain = session.newItemModel(.template("T/Plain.md"), in: "Work")
        plain.name = "One"
        #expect(await plain.create() == "Work/One.md")
        let meeting = session.newItemModel(.template("T/Meeting.md"), in: "Work")
        meeting.name = "Two"
        #expect(await meeting.create() == "Meetings/Two.md")
        #expect(meeting.failure == nil)
        #expect(session.openNotePath == "Meetings/Two.md")
    }

    @Test func aTemplateThatCannotBeReadSaysSo() async throws {
        let session = try await session(try TempFolder())
        defer { session.stop() }
        let model = session.newItemModel(.template("T/Gone.md"), in: "")
        #expect(await model.create() == nil)
        #expect(model.failure == .unreadableTemplate("T/Gone.md"))
    }

    @Test func aNoteThatCannotBeWrittenSaysSo() async throws {
        let folder = try TempFolder()
        // A file where the folder of the template should be.
        try folder.write("Meetings", "not a folder")
        try folder.write("T/Meeting.md", "---\nfolder: Meetings\n---\nbody\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.template("T/Meeting.md"), in: "")
        #expect(await model.create() == nil)
        #expect(model.failure == .notWritten)
        #expect(model.messages == [TemplateNoteFailure.notWritten.message])
    }

    /// The dialog says why nothing was made, not only what is wrong with the name (#1239).
    @Test func aLockedTemplateIsSaidInTheDialog() async throws {
        let folder = try TempFolder()
        // A locked template is an encrypted file: it is not text.
        try folder.writeBytes("T/Secret.md.n62lock", [0x00, 0xFF, 0xFE, 0x80])
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.template("T/Secret.md.n62lock"), in: "")
        #expect(model.messages.isEmpty)
        #expect(await model.create() == nil)
        #expect(model.messages == [TemplateNoteFailure.unreadableTemplate("T/Secret.md.n62lock").message])
    }

    @Test func aLockedFolderWithoutKeysSaysSoAndWritesNothing() async throws {
        let folder = try TempFolder()
        try LockedFolderStorage(vaultRoot: folder.url).mark("Secret")
        try folder.write("Secret/Old.md", "old\n")
        try folder.write("T/Plain.md", "body\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.template("T/Plain.md"), in: "Secret")
        model.name = "New"
        #expect(await model.create() == nil)
        #expect(model.failure == .keysUnavailable)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Secret/New.md").path))
    }

    @Test func thePreviousAndNextDayGoFromTheOpenDailyNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(session.openDailyNoteDate == nil)

        let noon = DateComponents(year: 2026, month: 3, day: 10, hour: 12)
        let day = try #require(Calendar(identifier: .gregorian).date(from: noon))
        let path = try #require(await session.openDailyNote(for: day))
        #expect(session.openDailyNoteDate.map { DailyNote.path(for: $0, settings: session.settings) } == path)
        let next = try #require(await session.openAdjacentDailyNote(1))
        #expect(next == DailyNote.path(for: DailyNote.day(1, from: day), settings: session.settings))
        #expect(await session.openAdjacentDailyNote(-1) == path)
    }
}
