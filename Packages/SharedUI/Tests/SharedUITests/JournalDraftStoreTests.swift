import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// What is typed in New Entry stays on the device until Done or Cancel (docs/09), of a protected journal only
/// encrypted (docs/16), and an entry whose journal is gone can go to another one.
@MainActor
@Suite struct JournalDraftStoreTests {
    private let word = "pelikan-typed"
    private let defaults = TestDefaults()

    private func photo(_ text: String) -> JournalPhoto {
        JournalPhoto(data: Data(text.utf8), fileExtension: "jpg")
    }

    private func files(_ support: TempFolder) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: support.url.path)) ?? [])
            .filter { !support.url.appendingPathComponent($0).hasDirectoryPath && $0.contains("JournalDrafts/") }
            .map { VaultPath.name(of: $0) }
            .filter { $0.contains(".") }
    }

    /// The journal was renamed or deleted on another device.
    private func rename(_ journal: String, to new: String, _ session: VaultSession, _ folder: TempFolder) async throws {
        let store = JournalStore(vault: session.vault)
        var settings = try #require(await session.journalSettings(of: journal))
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent(journal), to: folder.url.appendingPathComponent(new))
        try store.remove(journal)
        settings.path = new
        try store.save(settings)
        await session.reload()
    }

    // MARK: - Kept on the device

    @Test func anEntryComesBackAfterTheAppWasEnded() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        session.keepsEntryDrafts(in: support.url)
        try JournalStore(vault: session.vault).save(
            JournalSettings(path: "Diary", suggestions: true, recordPlace: true))
        let before = try everything(folder)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        await draft.load()
        draft.text = word
        draft.date = try #require(JournalDate("2026-12-05"))
        draft.add(JournalSuggestion(title: "Walk", photos: [photo("one")], activities: ["6 km"]))
        draft.writePlace("Harbor")
        session.scenePhaseDidChange(to: .background)
        #expect(filesContaining(word, below: support.url).count == 1)
        #expect(try everything(folder) == before, "nothing of it is in the vault")
        #expect(session.notesAtRiskOnQuit().isEmpty, "it is kept")
        #expect(session.hasUnsavedText(), "but not in the vault")
        session.stop()

        let next = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { next.stop() }
        next.keepsEntryDrafts(in: support.url)
        #expect(try #require(next.journalEntryDraft(in: "Other")).text.isEmpty, "each journal has its own")
        let back = try #require(next.journalEntryDraft(in: "Diary"))
        #expect(back.text == word && back.place == "Harbor" && back.date == JournalDate("2026-12-05"))
        #expect(back.picks.map(\.content) == [.photo(photo("one")), .text("6 km")])
        #expect(back.notice == nil)
        await back.load()
        #expect(await back.finish() == "Diary/2026-12-05.md")
        #expect(files(support).isEmpty, "Done leaves nothing")
        #expect(!next.hasUnsavedText())
        #expect(try #require(next.journalEntryDraft(in: "Diary")).text.isEmpty)
    }

    /// The app may end without going to the background first.
    @Test func whatIsTypedIsKeptAfterAMomentAndCancelRemovesIt() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        #expect(await eventually { !filesContaining(word, below: support.url).isEmpty })
        draft.text = ""
        #expect(files(support).isEmpty, "an erased text does not come back")
        draft.text = word
        draft.keep()
        #expect(!files(support).isEmpty)
        await draft.discard()
        #expect(files(support).isEmpty)
        draft.keep()
        #expect(files(support).isEmpty, "nothing is written after Cancel")
    }

    @Test func theFolderIsLeftOutOfBackupsAndARemovedPhotoIsRemoved() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        try JournalStore(vault: session.vault).save(JournalSettings(path: "Diary", suggestions: true))
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        await draft.load()
        draft.add(JournalSuggestion(title: "Walk", photos: [photo("one"), photo("two")]))
        #expect(draft.keep())
        #expect(files(support).filter { $0.hasSuffix(".jpg") }.count == 2)
        draft.remove(try #require(draft.picks.first).id)
        #expect(draft.keep())
        #expect(files(support).filter { $0.hasSuffix(".jpg") }.count == 1)
        let root = VaultSupportFolder.root(applicationSupport: support.url, vaultID: session.vault.id)
            .appendingPathComponent("JournalDrafts", isDirectory: true)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func aWriteThatFailsLeavesTheEntryBefore() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        #expect(draft.keep())
        let kept = URL(fileURLWithPath: try #require(filesContaining(word, below: support.url).first))
        let place = kept.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place)
        draft.text = "longer"
        #expect(!draft.keep())
        #expect(session.notesAtRiskOnQuit() == ["Diary"])
        session.stop()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place)
        #expect(filesContaining(word, below: support.url).count == 1)
    }

    @Test func aSecondSheetOfTheJournalLeavesTheKeptEntryAlone() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        let first = try #require(session.journalEntryDraft(in: "Diary"))
        first.text = word
        #expect(first.keep())
        let second = try #require(session.journalEntryDraft(in: "Diary"))
        #expect(second.text.isEmpty)
        second.text = "other"
        #expect(session.notesAtRiskOnQuit() == ["Diary"], "the second one is kept nowhere")
        await second.discard()
        #expect(!filesContaining(word, below: support.url).isEmpty)
        #expect(session.notesAtRiskOnQuit().isEmpty)
    }

    @Test func theKeptEntryFollowsARenameInTheApp() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        #expect(draft.keep())
        let model = JournalSettingsModel(
            session: session, settings: try #require(await session.journalSettings(of: "Diary")))
        model.name = "Years"
        if case .rename(let dialog) = await model.submit() { await dialog.submit() }
        #expect(folder.exists("Years") && draft.journal == "Years")
        #expect(draft.keep())
        #expect(files(support) == ["entry.json"], "one entry, under the new name")
        #expect(await draft.finish()?.hasPrefix("Years/") == true)
        #expect(files(support).isEmpty)
    }

    /// The vault closes while Done is writing: the entry is saved, so it must not be offered again.
    @Test func anEntrySavedWhileTheVaultClosesIsNotKept() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        await draft.load()
        draft.text = word
        let saving = Task { await draft.finish() }
        while !draft.isWorking { await Task.yield() }
        session.stop()
        #expect(!files(support).isEmpty, "kept until it is written")
        #expect(await saving.value != nil)
        #expect(filesContaining(word, below: folder.url).count == 1)
        #expect(files(support).isEmpty)
    }

    // MARK: - A protected journal

    @Test func anEntryOfAProtectedJournalIsKeptOnlyEncrypted() async throws {
        let journal = try await JournalFixture()
        let support = try TempFolder()
        let session = journal.session
        session.keepsEntryDrafts(in: support.url)
        session.openJournal(containing: "Trip")
        try JournalStore(vault: session.vault).save(JournalSettings(path: "Trip", suggestions: true))
        let draft = try #require(session.journalEntryDraft(in: "Trip"))
        await draft.load()
        draft.text = word
        draft.add(JournalSuggestion(title: "Walk", photos: [photo("pelikan-photo")]))
        #expect(draft.keep())
        #expect(files(support).count == 2 && files(support).allSatisfy { $0.hasSuffix(Vault.lockedSuffix) })
        #expect(filesContaining("pelikan", below: support.url).isEmpty)
        session.stop()

        let next = try await journal.secondWindow()
        defer { next.stop() }
        next.keepsEntryDrafts(in: support.url)
        let locked = try #require(next.journalEntryDraft(in: "Trip"))
        #expect(locked.text.isEmpty && locked.notice == .keptEntryIsLocked)
        locked.text = "new"
        #expect(!locked.keep(), "what cannot be read is not replaced")
        await locked.discard()
        #expect(files(support).count == 2)

        next.openJournal(containing: "Trip")
        let back = try #require(next.journalEntryDraft(in: "Trip"))
        #expect(back.text == word && back.picks.map(\.content) == [.photo(photo("pelikan-photo"))])
        await back.discard()
        #expect(files(support).isEmpty)
    }

    @Test func withoutTheKeysNothingIsKeptAndTheTextIsAtRisk() async throws {
        let journal = try await JournalFixture()
        let support = try TempFolder()
        let session = journal.session
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        session.openJournal(containing: "Trip")
        let draft = try #require(session.journalEntryDraft(in: "Trip"))
        draft.text = word
        for name in ["locked.json", "lock-keys"] {
            try FileManager.default.removeItem(at: journal.folder.url.appendingPathComponent(".note62/" + name))
        }
        #expect(!draft.keep())
        #expect(session.notesAtRiskOnQuit().contains("Trip"))
        #expect(filesContaining(word, below: support.url).isEmpty)
    }

    /// The journal is protected on another device after its entry was kept.
    @Test func aReadableEntryIsEncryptedWhenItsJournalBecomesProtected() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        #expect(draft.keep() && files(support) == ["entry.json"])
        draft.stopKeeping()
        try LockedFolderStorage(vaultRoot: folder.url).mark("Diary")
        session.refreshLockedFolders()
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        #expect(filesContaining(word, below: support.url).isEmpty)
    }

    /// The mark of the protection goes with the journal; the text may not become readable by that.
    @Test func anEntryOfAProtectedJournalThatIsGoneStaysEncrypted() async throws {
        let journal = try await JournalFixture()
        let support = try TempFolder()
        let session = journal.session
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        session.openJournal(containing: "Trip")
        let draft = try #require(session.journalEntryDraft(in: "Trip"))
        try LockedFolderStorage(vaultRoot: journal.folder.url).unmark("Trip")
        draft.text = word
        #expect(draft.keep())
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        #expect(filesContaining(word, below: support.url).isEmpty)
    }

    /// The same when the mark went while the app was not running.
    @Test func anEncryptedEntryThatComesBackStaysEncrypted() async throws {
        let journal = try await JournalFixture()
        let support = try TempFolder()
        journal.session.keepsEntryDrafts(in: support.url)
        journal.session.openJournal(containing: "Trip")
        let draft = try #require(journal.session.journalEntryDraft(in: "Trip"))
        draft.text = word
        journal.session.stop()
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        try LockedFolderStorage(vaultRoot: journal.folder.url).unmark("Trip")

        let next = try await journal.secondWindow()
        defer { next.stop() }
        next.keepsEntryDrafts(in: support.url)
        let back = try #require(next.journalEntryDraft(in: "Trip"))
        #expect(back.text == word)
        back.text += " more"
        #expect(back.keep())
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        #expect(filesContaining(word, below: support.url).isEmpty)
    }

    /// No mark changes then, only the place of the journal.
    @Test func aKeptEntryIsEncryptedWhenItsJournalMovesIntoAProtectedFolder() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Life")
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        #expect(draft.keep() && files(support) == ["entry.json"])
        draft.stopKeeping()
        _ = await session.moveItems(["Diary"], into: "Life")
        #expect(folder.exists("Life/Diary"), "not moved")
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        #expect(filesContaining(word, below: support.url).isEmpty)
    }

    // MARK: - The journal is gone

    @Test func anEntryWhoseJournalWasRenamedElsewhereGoesToTheChosenOne() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        await draft.load()
        draft.text = word
        try await rename("Diary", to: "Years", session, folder)
        #expect(await draft.finish() == nil)
        guard case .failed(.notFound) = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
        #expect(draft.text == word, "the text stays")
        #expect(draft.otherJournals.map(\.path).sorted() == ["Other", "Years"])
        #expect(!folder.exists("Diary"), "the old folder does not come back")
        #expect(draft.keep() && !files(support).isEmpty)
        #expect(await draft.finish(in: "Years")?.hasPrefix("Years/") == true)
        #expect(filesContaining(word, below: folder.url.appendingPathComponent("Years")).count == 1)
        #expect(files(support).isEmpty)
    }

    /// The entry was meant for a readable journal first; the chosen one is protected and its keys are not here.
    @Test func anEntryForAChosenProtectedJournalIsNotKeptReadable() async throws {
        let (folder, support) = (try TempFolder(), try TempFolder())
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.keepsEntryDrafts(in: support.url)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        await draft.load()
        draft.text = "first"
        try await rename("Diary", to: "Years", session, folder)
        #expect(await draft.finish() == nil)
        try LockedFolderStorage(vaultRoot: folder.url).mark("Other")
        #expect(await draft.finish(in: "Other") == nil)
        #expect(draft.notice == .failed(.keysUnavailable))
        draft.text = word
        #expect(!draft.keep(), "without the keys it is only in the memory")
        #expect(filesContaining(word, below: support.url).isEmpty)

        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(draft.keep())
        #expect(files(support) == ["entry.json" + Vault.lockedSuffix])
        #expect(await draft.finish(in: "Other") != nil)
        #expect(files(support).isEmpty && filesContaining(word, below: folder.url).isEmpty)
    }

    // MARK: - Leaving the vault

    private func model(_ support: TempFolder?) -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") }, watcherBackend: .polling(interval: 3600),
            applicationSupport: support?.url, defaults: defaults.defaults)
    }

    /// Opens another vault while New Entry is open, and returns how often the app asked.
    private func leave(_ first: TempFolder, _ model: AppModel) async throws -> Int {
        try first.write("Diary/2026-12-29.md", "# Day\n")
        let second = try TempFolder()
        var asked = 0
        model.confirmDiscard = { _ in
            asked += 1
            return false
        }
        await model.open(folder: first.url)
        let session = try #require(model.session)
        try JournalStore(vault: session.vault).save(JournalSettings(path: "Diary"))
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.text = word
        await model.open(folder: second.url)
        #expect((model.session === session) == (asked > 0))
        return asked
    }

    @Test func anotherVaultLeavesTheEntryOnTheDevice() async throws {
        let (first, support) = (try TempFolder(), try TempFolder())
        let model = model(support)
        defer { model.shutdown() }
        #expect(try await leave(first, model) == 0)
        await model.open(folder: first.url)
        let session = try #require(model.session)
        #expect(try #require(session.journalEntryDraft(in: "Diary")).text == word)
    }

    @Test func anotherVaultAsksWhenTheEntryIsKeptNowhere() async throws {
        let model = model(nil)
        defer { model.shutdown() }
        #expect(try await leave(try TempFolder(), model) == 1)
    }
}
