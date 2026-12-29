import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// New Entry with suggestions and the place (ADR 0015, J8): only what the user picked reaches the entry, by the
/// settings of the journal, and nothing of a protected journal is ever readable on the disk.
@MainActor
@Suite struct JournalEntryDraftTests {
    private let day = JournalDate(year: 2026, month: 12, day: 30)!

    /// New Entry of the journal `Diary` with the given settings.
    private func draft(
        _ session: VaultSession, suggestions: Bool = true, recordPlace: Bool = false
    ) async throws -> JournalEntryDraft {
        try set(session, suggestions: suggestions, recordPlace: recordPlace)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        draft.date = day
        await draft.load()
        return draft
    }

    private func set(_ session: VaultSession, suggestions: Bool = true, recordPlace: Bool) throws {
        try JournalStore(vault: session.vault).save(
            JournalSettings(path: "Diary", suggestions: suggestions, recordPlace: recordPlace))
    }

    private func photo(_ text: String) -> JournalPhoto {
        JournalPhoto(data: Data(text.utf8), fileExtension: "jpg")
    }

    private func attachments(_ folder: TempFolder) throws -> [String] {
        try everything(folder).filter { $0.hasPrefix("Diary/attachments/") }.sorted()
    }

    @Test func onlyWhatWasPickedAndKeptReachesTheEntry() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session)
        let before = try everything(folder)
        #expect(!draft.canFinish)
        #expect(await draft.finish() == nil)
        draft.text = "A calm day.\n"
        draft.add(
            JournalSuggestion(
                title: "Morning", photos: [photo("one"), photo("two")], activities: ["Walk,\n6 km", "Run"]))
        draft.add(JournalSuggestion(title: "Morning", photos: [photo("one")]))
        #expect(draft.picks.count == 4, "the same thing twice is one")
        #expect(try everything(folder) == before, "nothing is written before the entry is saved")
        draft.remove(try #require(draft.picks.first { $0.content.photo == photo("two") }).id)
        draft.remove(try #require(draft.picks.first { $0.content.text == "Run" }).id)

        #expect(await draft.finish() == "Diary/2026-12-30.md")
        let stored = try attachments(folder)
        #expect(stored.count == 1)
        #expect(try fileBytes(folder, try #require(stored.first)) == Data("one".utf8))
        let name = VaultPath.name(of: try #require(stored.first))
        let text = withoutNewID(try session.vault.readNote(at: "Diary/2026-12-30.md"))
        #expect(text.hasPrefix("A calm day.\n\nWalk, 6 km\n\n![") && text.contains(name))
        #expect(!text.contains("Morning") && !text.contains("Run"))
    }

    @Test func somethingWithoutItsOwnFormGoesInByItsName() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session)
        draft.add(JournalSuggestion(title: "A song"))
        #expect(draft.picks.map(\.content) == [.text("A song")])
        draft.add(JournalSuggestion(title: "A photo", hasUnreadablePhoto: true))
        #expect(draft.picks.count == 1 && draft.notice == .photoUnreadable)
    }

    @Test func aJournalWithoutSuggestionsTakesNone() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session, suggestions: false, recordPlace: true)
        #expect(!draft.offersSuggestions)
        draft.add(JournalSuggestion(title: "Walk", photos: [photo("one")], places: ["Harbor"]))
        #expect(draft.picks.isEmpty && draft.place.isEmpty)
    }

    // MARK: - The place

    @Test func thePlaceIsOffByDefault() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try #require(session.journalEntryDraft(in: "Other"))
        #expect(!draft.recordsPlace, "also before the settings are read")
        await draft.load()
        #expect(draft.offersSuggestions && !draft.recordsPlace)
        draft.offerCurrentPlace("Old Town")
        draft.add(JournalSuggestion(title: "Visit to Harbor", places: ["Harbor"]))
        #expect(draft.picks.isEmpty && draft.place.isEmpty)
        #expect(draft.notice == .placeNotRecorded)
        draft.add(JournalSuggestion(title: "Walk at Harbor", activities: ["Walk"], places: ["Harbor"]))
        #expect(draft.notice == nil)
        let path = try #require(await draft.finish())
        let text = try session.vault.readNote(at: path)
        #expect(withoutNewID(text) == "Walk\n" && !text.contains("place"))
    }

    @Test func thePlaceIsAPropertyOfTheEntry() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let cases = [("Calm", "Harbor: north"), ("---\nnot closed", "Harbor"), ("---\na: b\n---\nx", "Harbor")]
        for (text, name) in cases {
            let draft = try await draft(session, recordPlace: true)
            draft.text = text
            draft.add(JournalSuggestion(title: "Visit", places: [name, name]))
            #expect(draft.place == name)
            let path = try #require(await draft.finish())
            let note = try session.vault.readNote(at: path)
            guard case .properties(let properties) = FrontmatterEditing.state(of: note) else {
                Issue.record("no properties: \(note)")
                continue
            }
            #expect(properties.first { $0.key == "place" }?.value == .text(name))
            #expect(note.hasSuffix(text.replacing("---\na: b\n---\n", with: "") + "\n"))
        }
    }

    @Test func theCurrentPlaceIsOnlyForTodayAndNeverOverSomethingElse() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session, recordPlace: true)
        let today = try #require(JournalDate(session.now()))
        draft.date = JournalDate(year: 1999, month: 5, day: 1)!
        #expect(!draft.wantsCurrentPlace, "the position is not read")
        draft.offerCurrentPlace("Old Town")
        #expect(draft.place.isEmpty)
        draft.date = today
        #expect(draft.wantsCurrentPlace)
        draft.offerCurrentPlace(" ")
        #expect(draft.wantsCurrentPlace)
        draft.offerCurrentPlace("Old Town")
        #expect(!draft.wantsCurrentPlace, "it is read once")
        #expect(draft.place == "Old Town" && !draft.canFinish, "a place alone makes no entry")
        draft.date = JournalDate(year: 1999, month: 5, day: 1)!
        #expect(draft.place.isEmpty)

        draft.date = today
        draft.offerCurrentPlace("Old Town")
        draft.add(JournalSuggestion(title: "Visit", places: ["Harbor"]))
        #expect(draft.place == "Harbor")
        draft.writePlace("")
        draft.add(JournalSuggestion(title: "Visit", places: ["Harbor"]))
        #expect(!draft.wantsCurrentPlace)
        draft.offerCurrentPlace("Old Town")
        #expect(draft.place.isEmpty, "the user deleted it")
    }

    @Test func thePositionIsNotReadBeforeTheSettingsOrWithoutThePlace() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        try set(session, recordPlace: true)
        let draft = try #require(session.journalEntryDraft(in: "Diary"))
        #expect(!draft.wantsCurrentPlace)
        await draft.load()
        #expect(draft.wantsCurrentPlace)
        let without = try await self.draft(session, recordPlace: false)
        without.date = try #require(JournalDate(session.now()))
        #expect(!without.wantsCurrentPlace)
    }

    @Test func aPlaceIsNamedByThePartOfTheCityAndTheCity() {
        #expect(JournalText.place(partOfCity: "Old Town", city: "Prague") == "Old Town, Prague")
        #expect(JournalText.place(partOfCity: nil, city: "Prague") == "Prague")
        #expect(JournalText.place(partOfCity: "Prague", city: "Prague") == "Prague")
        #expect(JournalText.place(partOfCity: "", city: nil) == nil)
    }

    @Test func aPlaceIsNotWrittenWhenTheJournalStoppedRecordingItMeanwhile() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session, recordPlace: true)
        draft.text = "Calm"
        draft.writePlace("Harbor")
        try set(session, recordPlace: false)
        let path = try #require(await draft.finish())
        #expect(!(try session.vault.readNote(at: path)).contains("Harbor"))
    }

    // MARK: - A protected journal

    @Test func nothingOfAProtectedJournalIsEverReadableOnTheDisk() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        let draft = try await draft(session, recordPlace: true)
        draft.text = secret
        draft.add(
            JournalSuggestion(title: secret, photos: [photo(secret)], activities: ["Walk \(secret)"], places: [secret]))
        #expect(await draft.finish() == "Diary/2026-12-30.md.n62lock")
        let stored = try attachments(folder)
        #expect(stored.count == 1 && stored.allSatisfy { $0.hasSuffix(".jpg.n62lock") })
        #expect(filesContaining(secret, below: folder.url).isEmpty)
        #expect(try everything(folder).allSatisfy { !$0.contains(secret) })
        #expect(session.locks.state == .locked, "the public key is enough")
    }

    @Test func aPictureThatCannotBeStoredLeavesNothingBehindAndLosesNothing() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try await draft(session)
        try folder.write("Diary/attachments", "a file in the way of the folder")
        let before = try everything(folder)
        draft.text = "Calm"
        draft.add(JournalSuggestion(title: "Morning", photos: [photo("one")]))
        #expect(await draft.finish() == nil)
        guard case .photoNotStored = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
        #expect(session.attachmentFailure == nil, "said in New Entry")
        #expect(draft.text == "Calm" && draft.picks.count == 1)
        await draft.discard()
        #expect(try everything(folder).filter { !$0.hasPrefix(".") } == before.filter { !$0.hasPrefix(".") })

        try folder.remove("Diary/attachments")
        #expect(await draft.finish() == "Diary/2026-12-30.md")
        #expect(try attachments(folder).count == 1)
        #expect(withoutNewID(try session.vault.readNote(at: "Diary/2026-12-30.md")).hasPrefix("Calm\n\n!["))
    }

    /// The second picture has a name that no file can have.
    @Test(arguments: [false, true]) func aFailedAttemptIsTakenBackAndTheNextOneFollowsTheDay(
        isProtected: Bool
    ) async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        if isProtected {
            _ = try await session.locks.setUp(password: "pw", withRecovery: false)
            _ = try await session.lockFolder("Diary")
        }
        let suffix = isProtected ? ".n62lock" : ""
        let draft = try await draft(session)
        let files = { try everything(folder).filter { $0.hasPrefix("Diary/20") || $0.hasPrefix("Diary/attachments/") } }
        let before = try files()
        draft.text = "Calm"
        let broken = JournalPhoto(data: Data("two".utf8), fileExtension: String(repeating: "x", count: 300))
        draft.add(JournalSuggestion(title: "Morning", photos: [photo("one"), broken]))
        #expect(await draft.finish() == nil)
        guard case .photoNotStored = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
        #expect(try files() == before, "neither the first picture nor the empty entry stays")
        #expect(draft.text == "Calm" && draft.picks.count == 2)

        draft.date = try #require(JournalDate(year: 2026, month: 12, day: 24))
        draft.remove(try #require(draft.picks.last).id)
        #expect(await draft.finish() == "Diary/2026-12-24.md" + suffix)
        #expect(try attachments(folder).count == 1)
        #expect(try !everything(folder).contains("Diary/2026-12-30.md" + suffix))
    }

    @Test func withoutTheKeysNothingIsWritten() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        let draft = try await draft(session)
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        draft.add(JournalSuggestion(title: "Morning", photos: [photo(secret)]))
        #expect(await draft.finish() == nil)
        #expect(draft.notice == .failed(.keysUnavailable) && draft.picks.count == 1)
        #expect(try everything(folder) == before)
    }

    // MARK: - The journal closes while New Entry is open

    /// An open protected journal with New Entry over it.
    private func openDraft(_ folder: TempFolder) async throws -> (VaultSession, JournalEntryDraft) {
        let session = try await journalSession(folder)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        let draft = try await draft(session, recordPlace: true)
        try await session.locks.unlock(password: "pw")
        session.openJournal(containing: "Diary")
        #expect(session.canRead("Diary"))
        return (session, draft)
    }

    @Test func whatIsWrittenIsSavedEncryptedWhenTheJournalCloses() async throws {
        let folder = try TempFolder()
        let (session, draft) = try await openDraft(folder)
        defer { session.stop() }
        draft.text = secret
        draft.add(JournalSuggestion(title: "Morning", photos: [photo(secret)]))
        session.closeJournal(containing: "Diary")
        #expect(!session.canRead("Diary"))
        #expect(await draft.journalClosed())
        #expect(try everything(folder).contains("Diary/2026-12-30.md.n62lock"))
        #expect(try attachments(folder).count == 1)
        #expect(filesContaining(secret, below: folder.url).isEmpty)
        #expect(!session.canRead("Diary"), "saving does not open the journal again")
    }

    @Test func anEmptyEntryLeavesNothingWhenTheJournalCloses() async throws {
        let folder = try TempFolder()
        let (session, draft) = try await openDraft(folder)
        defer { session.stop() }
        let before = try everything(folder)
        draft.writePlace("Harbor")
        session.closeJournal(containing: "Diary")
        #expect(await draft.journalClosed())
        #expect(try everything(folder) == before)
    }

    @Test func anEntryThatCannotBeSavedStaysWhenTheJournalCloses() async throws {
        let folder = try TempFolder()
        let (session, draft) = try await openDraft(folder)
        defer { session.stop() }
        draft.text = secret
        draft.writePlace("Harbor")
        draft.add(JournalSuggestion(title: "Morning", photos: [photo(secret)]))
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        session.closeJournal(containing: "Diary")
        #expect(!(await draft.journalClosed()), "New Entry stays")
        #expect(!session.canRead("Diary"), "the journal is closed all the same")
        #expect(draft.notice == .failed(.keysUnavailable))
        #expect(draft.text == secret && draft.place == "Harbor" && draft.picks.count == 1)
        #expect(draft.canFinish, "it can be tried again")
        #expect(try everything(folder) == before)
        #expect(filesContaining(secret, below: folder.url).isEmpty)
    }
}
