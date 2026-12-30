import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// New Journal Entry of Shortcuts (docs/10, "App Intents"): which journals are offered by name, and that a locked one is
/// only written. `journalSession` makes the journals `Diary` and `Other`.
@MainActor
@Suite struct IntentJournalsTests {
    private let scratch = TestDefaults("intent-journals")

    private func lockedSession(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await journalSession(folder, preferences: scratch.defaults)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        session.locks.lock()
        return session
    }

    private func id(_ session: VaultSession, _ path: String) -> IntentNoteID {
        .path(vault: session.vault.id, path: path)
    }

    @Test func aProtectedJournalIsOfferedOnlyWhenItIsAllowed() async throws {
        let folder = try TempFolder()
        let session = try await lockedSession(folder)
        defer { session.stop() }
        #expect(await session.intentJournals().map(\.name) == ["Other"])
        #expect(await session.intentJournals(with: [id(session, "Diary")]).isEmpty)
        let before = try everything(folder)
        await #expect(throws: NoteIntentFailure.journalGone) {
            try await session.intentAddJournalEntry(secret, to: id(session, "Diary"))
        }
        #expect(try everything(folder) == before)

        session.setOffersInShortcuts(true, "Diary")
        #expect(await session.intentJournals().map(\.name) == ["Diary", "Other"])
        #expect(await session.intentJournals(matching: "dia").map(\.name) == ["Diary"])
        // The choice stays on the device.
        #expect(try everything(folder) == before)

        session.setOffersInShortcuts(false, "diary")
        #expect(await session.intentJournals().map(\.name) == ["Other"])
        await #expect(throws: NoteIntentFailure.journalGone) {
            try await session.intentAddJournalEntry(secret, to: id(session, "Diary"))
        }
    }

    @Test func anEntryOfALockedJournalIsEncryptedAndTheJournalStaysLocked() async throws {
        let folder = try TempFolder()
        let session = try await lockedSession(folder)
        defer { session.stop() }
        session.setOffersInShortcuts(true, "Diary")
        let path = try await session.intentAddJournalEntry(secret, to: id(session, "Diary"))
        #expect(path.hasPrefix("Diary/") && path.hasSuffix(".md.n62lock"))
        #expect(session.locks.state == .locked && !session.canRead(path))
        let data = try Data(contentsOf: folder.url.appendingPathComponent(path))
        #expect(data.starts(with: Data("N62LOCK ".utf8)) && data.range(of: Data(secret.utf8)) == nil)

        // Without the keys nothing is written, least of all readable.
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        await #expect(throws: NoteIntentFailure.journalKeysMissing) {
            try await session.intentAddJournalEntry(secret, to: id(session, "Diary"))
        }
        #expect(try everything(folder) == before)
    }

    @Test func anEntryOfAnOpenJournalIsANoteOfToday() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder, preferences: scratch.defaults)
        defer { session.stop() }
        let today = try #require(NoteDates.calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 9)))
        session.now = { today }
        let path = try await session.intentAddJournalEntry("Snow.", to: id(session, "Other"))
        #expect(path == "Other/2026-12-30.md")
        #expect(try withoutNewID(session.vault.readNote(at: path)) == "Snow.\n")
        await #expect(throws: NoteIntentFailure.empty) {
            try await session.intentAddJournalEntry(" \n", to: id(session, "Other"))
        }
        // A folder that is no journal.
        await #expect(throws: NoteIntentFailure.journalGone) {
            try await session.intentAddJournalEntry("x", to: id(session, "Life"))
        }
    }

    @Test func anExcludedFolderWinsOverTheSwitch() async throws {
        let folder = try TempFolder()
        let session = try await lockedSession(folder)
        defer { session.stop() }
        session.setOffersInShortcuts(true, "Diary")
        let settings = SpotlightSettings(excludedFolders: ["Diary", "Other"])
        #expect(await session.intentJournals(settings: settings).isEmpty)
        await #expect(throws: NoteIntentFailure.journalGone) {
            try await session.intentAddJournalEntry(secret, to: id(session, "Diary"), settings: settings)
        }
    }

    @Test func nothingIsOfferedOrWrittenWhileAMarkIsNotDownloaded() async throws {
        let gone = "." + JournalStore.identifier(for: "Gone") + ".json.icloud"
        for mark in [".note62/journals/" + gone, ".note62/locked-folders/" + gone] {
            let folder = try TempFolder()
            let session = try await lockedSession(folder)
            defer { session.stop() }
            session.setOffersInShortcuts(true, "Diary")
            try folder.write(mark, "")
            #expect(await session.intentJournals().isEmpty)
            await #expect(throws: NoteIntentFailure.protectionUnclear) {
                try await session.intentAddJournalEntry(secret, to: id(session, "Other"))
            }
        }
    }

    @Test func theSwitchFollowsARenameAndANewJournalStartsWithoutIt() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder, preferences: scratch.defaults)
        defer { session.stop() }
        session.setOffersInShortcuts(true, "Diary")
        session.moveJournalsOfShortcuts([(from: "Diary", to: "Days")])
        #expect(session.offersInShortcuts("Days") && !session.offersInShortcuts("Diary"))

        session.setOffersInShortcuts(true, "Journals/Fresh")
        _ = try await session.createJournal(named: "Fresh", settings: JournalSettings(path: ""))
        #expect(!session.offersInShortcuts("Journals/Fresh"))
    }
}
