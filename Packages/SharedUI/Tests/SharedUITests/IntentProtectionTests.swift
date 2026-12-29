import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Every intent that writes, and what one left on a locked device, while a mark of a protected folder cannot be read
/// (docs/10, "App Intents", docs/16). `journalSession` makes the journals `Diary` and `Other`.
@MainActor
@Suite struct IntentProtectionTests {
    private let scratch = TestDefaults("intent-protection")

    private func marks(_ folder: TempFolder) -> URL { folder.url.appending(path: ".note62/locked-folders") }

    private func makeSession(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("Inbox/A.md", "# A\n")
        try folder.write("Life/Run.md", "---\nhabit: every day\n---\n\n## !record\n")
        try folder.write("Templates/Plain.md", "# {{title}}\n")
        return try await journalSession(folder, preferences: scratch.defaults)
    }

    private func isEncrypted(_ path: String, in folder: TempFolder) throws -> Bool {
        path.hasSuffix(".n62lock") && (try? LockedFile.keyID(of: fileBytes(folder, path))) != nil
    }

    private func mailbox(_ group: TempFolder, for session: VaultSession) throws -> IntentRecordMailbox {
        let mailbox = IntentRecordMailbox(directory: group.url.appending(path: IntentRecord.folderName))
        for (kind, text) in [(IntentRecord.Kind.inbox, "synthetic-left"), (.task, "- [ ] synthetic-left-task")] {
            try mailbox.submit(IntentRecord(vaultID: session.vault.id, kind: kind, text: text))
        }
        return mailbox
    }

    @Test func noIntentWritesUntilItIsKnownWhichFoldersAreProtected() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = IntentNoteID.path(vault: session.vault.id, path: "Life/Note.md")
        let habit = IntentNoteID.path(vault: session.vault.id, path: "Life/Run.md")
        let journal = IntentNoteID.path(vault: session.vault.id, path: "Other")
        let writes: [(name: String, run: @MainActor () async throws -> String)] = [
            ("note", { try await session.intentCreateNote(title: "New", text: "synthetic-note") }),
            ("folder", { try await session.intentCreateNote(title: "New", text: "synthetic-in", folder: "Life") }),
            ("template", { try await session.intentCreateNote(title: "T", text: "synthetic-t", template: "Plain") }),
            ("inbox", { try await session.intentAddToInbox("synthetic-inbox") }),
            ("task", { try await session.intentAddTask("synthetic-task") }),
            ("task in a note", { try await session.intentAddTask("synthetic-task", note: note) }),
            ("append", { try await session.intentAppend("synthetic-append", to: note) }),
            ("habit", { try await session.intentCheckHabit(habit, value: "synthetic-value") }),
            ("daily note", { try await session.intentOpenDaily() }),
            ("journal", { try await session.intentAddJournalEntry("synthetic-entry", to: journal) }),
        ]
        // The mark of a folder that is not in the vault: it could be of any folder in another spelling.
        let mark = marks(folder).appending(path: "." + JournalStore.identifier(for: "Gone") + ".json.icloud")
        try FileManager.default.createDirectory(at: marks(folder), withIntermediateDirectories: true)
        try Data().write(to: mark)
        let group = try TempFolder()
        let mailbox = try mailbox(group, for: session)
        let intake = IntentRecordIntake(mailbox: mailbox)
        let before = try everything(folder)
        for write in writes {
            await #expect(throws: NoteIntentFailure.protectionUnclear, "\(write.name)") { _ = try await write.run() }
        }
        #expect(await intake.drain(into: session) == .init(written: 0, kept: 2))
        #expect(mailbox.pending().count == 2)
        #expect(try everything(folder) == before)
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)

        try FileManager.default.removeItem(at: mark)
        for write in writes {
            await #expect(throws: Never.self, "\(write.name)") { _ = try await write.run() }
        }
        #expect(await intake.drain(into: session) == .init(written: 2, kept: 0))
        #expect(mailbox.pending().isEmpty)
    }

    /// The folder is recognized by the name of its mark, so what is written there is encrypted or refused.
    @Test func aFolderWhoseMarkIsNotDownloadedTakesNothingReadable() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        for name in ["Inbox", "Diary"] { _ = try await session.lockFolder(name) }
        session.locks.lock()
        for name in try FileManager.default.contentsOfDirectory(atPath: marks(folder).path) {
            try FileManager.default.removeItem(at: marks(folder).appending(path: name))
            try Data().write(to: marks(folder).appending(path: CloudPlaceholder.name(for: name)))
        }
        #expect(try isEncrypted(try await session.intentAddToInbox("synthetic-inbox"), in: folder))
        let made = try await session.intentCreateNote(title: "T", text: "synthetic-t", template: "Plain")
        #expect(try isEncrypted(made, in: folder))
        await #expect(throws: NoteIntentFailure.locked) { try await session.intentAddTask("synthetic-task") }
        await #expect(throws: NoteIntentFailure.folderGone) {
            try await session.intentCreateNote(title: "New", text: "synthetic-in", folder: "Inbox")
        }

        let journal = IntentNoteID.path(vault: session.vault.id, path: "Diary")
        await #expect(throws: NoteIntentFailure.journalGone) {
            try await session.intentAddJournalEntry("synthetic-entry", to: journal)
        }
        session.setOffersInShortcuts(true, "Diary")
        #expect(try isEncrypted(try await session.intentAddJournalEntry("synthetic-entry", to: journal), in: folder))

        // The note left on a locked device is encrypted, the task waits.
        let group = try TempFolder()
        let mailbox = try mailbox(group, for: session)
        #expect(await IntentRecordIntake(mailbox: mailbox).drain(into: session) == .init(written: 1, kept: 1))
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
        #expect(!session.isProtectionUnclear && session.locks.state == .locked)
    }
}
