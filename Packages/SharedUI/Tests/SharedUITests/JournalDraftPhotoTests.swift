#if canImport(AppKit)
import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Photos in New Entry of the page of a journal on the Mac (#1545): they wait in the form, and only what writes the
/// entry puts them into the vault.
@MainActor
@Suite struct JournalDraftPhotoTests {
    private let source: TempFolder

    init() throws { source = try TempFolder() }

    /// Photos beside the vault, each with other bytes.
    private func photos(_ names: String...) throws -> [URL] {
        try names.map {
            try source.writeBytes($0, imageBytes(secret + $0))
            return source.url.appendingPathComponent($0)
        }
    }

    private func form(_ session: VaultSession, in journal: String = "Diary") throws -> JournalEntryDraft {
        session.showJournal(atPath: journal)
        session.beginJournalEntry(in: journal)
        let draft = try #require(session.journalDraft(in: journal))
        draft.date = try #require(JournalDate("2027-01-02"))
        return draft
    }

    private func stored(_ folder: TempFolder, _ journal: String = "Diary") throws -> [String] {
        try everything(folder).filter { $0.hasPrefix("\(journal)/attachments/") && !$0.contains("/pic.") }.sorted()
    }

    @Test func aPhotoNeitherWritesIntoTheVaultNorOpensTheEditor() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        let before = try everything(folder)
        await session.addPhotos(try photos("sea.png"), to: draft)
        #expect(try everything(folder) == before, "nothing is in the vault before Done")
        #expect(session.journalDraft(in: "Diary") === draft, "the form stays")
        #expect(session.openNote == nil && session.shownJournalPath == "Diary")
    }

    @Test func doneWritesTheTextAndThePhotosInTheirOrder() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        draft.text = "By the sea"
        let files = try photos("sea.png", "pier.png", "boat.png")
        await session.addPhotos(Array(files[..<2]), to: draft)
        await session.addPhotos(Array(files[1...]), to: draft)
        #expect(draft.picks.map { $0.content.photo?.name } == ["sea", "pier", "boat"], "the same photo twice is one")
        #expect(session.notesAtRiskOnQuit() == ["Diary"])
        // The originals are not needed any more.
        try source.remove("sea.png")
        await session.finishJournalDraft(draft)

        #expect(session.journalDraft(in: "Diary") == nil && session.notesAtRiskOnQuit().isEmpty)
        #expect(session.openNote == nil && session.shownJournalPath == "Diary", "back in the timeline")
        let text = withoutNewID(try session.vault.readNote(at: "Diary/2027-01-02.md"))
        let links = text.split(separator: "\n").filter { $0.hasPrefix("![") }
        #expect(text.hasPrefix("By the sea\n\n!["))
        #expect(links.count == 3)
        for (link, name) in zip(links, ["sea-", "pier-", "boat-"]) { #expect(link.contains(name)) }
        #expect(try stored(folder).count == 3)
    }

    @Test func photosAloneAreAnEntryAndOneThatWasTakenOutIsNotInIt() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        await session.addPhotos(try photos("sea.png", "pier.png"), to: draft)
        #expect(session.hasUnsavedText())
        draft.remove(try #require(draft.picks.first).id)
        await session.finishJournalDraft(draft)
        let files = try stored(folder)
        #expect(files.count == 1 && files[0].contains("/pier-"))
        #expect(!(try session.vault.readNote(at: "Diary/2027-01-02.md")).contains("sea"))

        // With the last photo taken out there is nothing to write.
        let empty = try form(session)
        await session.addPhotos(try photos("boat.png"), to: empty)
        empty.remove(try #require(empty.picks.first).id)
        #expect(!empty.isUnwritten && session.notesAtRiskOnQuit().isEmpty)
        let before = try everything(folder)
        await session.finishJournalDraft(empty)
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(try everything(folder) == before)
    }

    @Test func cancelThrowsThePhotosAway() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        let before = try everything(folder)
        await session.addPhotos(try photos("sea.png"), to: draft)
        #expect(draft.isUnwritten, "Cancel asks first")
        await session.discardJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(try everything(folder) == before)
    }

    /// The page goes away while the photos are still being read.
    @Test func leavingWaitsForThePhotosThatAreBeingRead() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        let files = try photos("sea.png", "pier.png")
        let adding = Task { await session.addPhotos(files, to: draft) }
        while !draft.isUnwritten { await Task.yield() }
        await session.finishJournalDraft(draft)
        await adding.value
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(try stored(folder).count == 2)

        // Chosen too late: the window says so, and nothing is written.
        let before = try everything(folder)
        await session.addPhotos(files, to: draft)
        #expect(session.attachmentFailure != nil)
        #expect(try everything(folder) == before)
    }

    @Test func aFileThatCannotBeReadIsLeftOutAndTheOthersStay() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        let gone = source.url.appendingPathComponent("gone.png")
        await session.addPhotos([gone] + (try photos("sea.png")), to: draft)
        #expect(draft.picks.count == 1)
        guard case .photosNotAdded(let failures) = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
        #expect(failures.map(\.name) == ["gone.png"])
        #expect(JournalText.message(.photosNotAdded(failures)).contains("gone.png"))
        #expect(session.attachmentFailure == nil, "said in the form")
        await session.addPhotos(try photos("pier.png"), to: draft)
        #expect(draft.notice == nil && draft.picks.count == 2)
    }

    @Test func whatCannotBeWrittenStaysAndFollowsTheJournal() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        draft.text = "By the sea"
        await session.addPhotos(try photos("sea.png"), to: draft)
        try folder.write("Diary/attachments", "a file in the way of the folder")
        let before = try everything(folder)
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary") === draft && draft.text == "By the sea" && draft.picks.count == 1)
        guard case .photoNotStored(let failure) = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
        #expect(failure.name == "sea.png")
        #expect(try !everything(folder).contains("Diary/2027-01-02.md"), "no empty entry stays")
        #expect(try everything(folder).filter { !$0.hasPrefix(".") } == before.filter { !$0.hasPrefix(".") })

        session.remapPaths([(from: "Diary", to: "Other")])
        #expect(session.journalDraft(in: "Other") === draft && draft.picks.count == 1)
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Other") == nil)
        #expect(try stored(folder, "Other").count == 1)
    }

    // MARK: - The rules of inserted files

    @Test func thePhotosLoseTheirLocation() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let draft = try form(session)
        let photo = source.url.appendingPathComponent("trip.jpg")
        try SyntheticPhoto.data(.jpeg).write(to: photo)
        await session.addPhotos([photo], to: draft)
        await session.finishJournalDraft(draft)
        let path = try #require(try stored(folder).first)
        #expect(SyntheticPhoto.places(in: try fileBytes(folder, path)) == [])
    }

    /// The photo of 51 MB is an empty file with a length, so nothing is read.
    @Test func aProtectedJournalTakesNoPhotoOverItsLimit() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        let large = source.url.appendingPathComponent("large.png")
        try source.writeBytes("large.png", [])
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(LockedAttachment.maximumPlainSize + 1))
        try handle.close()
        let draft = try form(session, in: "Trip")
        await session.addPhotos([large], to: draft)
        #expect(draft.picks.isEmpty)
        guard case .photosNotAdded = draft.notice else {
            Issue.record("\(String(describing: draft.notice))")
            return
        }
    }

    // MARK: - A protected journal

    @Test func thePhotosOfAProtectedJournalAreNeverReadableOnTheDisk() async throws {
        let fixture = try await JournalFixture()
        let (session, folder) = (fixture.session, fixture.folder)
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        let draft = try form(session, in: "Trip")
        let before = try everything(folder)
        await session.addPhotos(try photos("sea.png"), to: draft)
        #expect(try everything(folder) == before)
        session.locks.lock()
        #expect(session.shownJournalDraft(in: "Trip", isClosed: true) == nil)
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Trip") == nil)
        #expect(session.locks.state == .locked, "the public key is enough")
        #expect(folder.exists("Trip/2027-01-02.md.n62lock"))
        let files = try stored(folder, "Trip").filter { $0.contains("/sea-") }
        #expect(files.count == 1 && files.allSatisfy { $0.hasSuffix(".png.n62lock") })
        #expect(filesContaining(secret + "sea.png", below: folder.url).isEmpty)
    }

    @Test func photosThatCannotBeWrittenStayInFrontOfTheClosedJournal() async throws {
        let fixture = try await JournalFixture()
        let (session, folder) = (fixture.session, fixture.folder)
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        let draft = try form(session, in: "Trip")
        await session.addPhotos(try photos("sea.png"), to: draft)
        session.locks.lock()
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        await session.finishJournalDraft(draft)
        #expect(session.shownJournalDraft(in: "Trip", isClosed: true) === draft)
        #expect(draft.notice == .failed(.keysUnavailable) && draft.picks.count == 1)
        #expect(try everything(folder) == before)
        // Another photo does not hide the form behind the lock.
        await session.addPhotos([source.url.appendingPathComponent("gone.png")], to: draft)
        #expect(session.shownJournalDraft(in: "Trip", isClosed: true) === draft)
    }
}
#endif
