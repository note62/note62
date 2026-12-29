import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A synchronization brings the mark of a journal while the window shows something of its folder, and something else
/// happens before the next tick: whatever the window remembers of the marks, the content goes with that tick
/// (ADR 0015, docs/16).
@MainActor
@Suite struct JournalMarkArrivalTests {
    /// Every place that changes what the window remembers of the marks.
    enum Meanwhile: CaseIterable {
        case nothing, anotherOpens, anotherCloses, unlockedAgain, lockedAndUnlocked, rememberedAlready
    }

    private static let entry = "Private/One.md.n62lock"
    private static let picture = "Private/attachments/pic.png.n62lock"

    @Test(arguments: Meanwhile.allCases)
    func theOpenEntryGoes(meanwhile: Meanwhile) async throws {
        let journal = try await fixture()
        let session = journal.session
        defer { session.stop() }
        await journal.show(Self.entry)
        try await markArrives(in: session, meanwhile)
        session.locks.tick()
        #expect(session.note == .locked(path: Self.entry) && session.openNote == nil)
        expectQuietTick(session)
    }

    /// The sheet of the iPhone and iPad and the view of the Mac read an attachment through the session, and they read
    /// it again when `journalRevision` or `attachmentGeneration` moves.
    @Test(arguments: Meanwhile.allCases)
    func theShownAttachmentGoes(meanwhile: Meanwhile) async throws {
        let journal = try await fixture()
        let session = journal.session
        defer { session.stop() }
        let sheet = ShownProtectedAttachment(session: session, path: Self.picture)
        await sheet.load()
        #expect(sheet.content == .data(Data(imageBytes("a"))))
        try await markArrives(in: session, meanwhile)
        let (revision, generation) = (session.locks.journalRevision, session.attachmentGeneration)
        session.locks.tick()
        // Locking drops the content by itself.
        if meanwhile != .lockedAndUnlocked {
            #expect(session.locks.journalRevision > revision && session.attachmentGeneration > generation)
        }
        await sheet.load()
        #expect(sheet.content == .locked)
        expectQuietTick(session)
        sheet.stop()
    }

    /// The preview of a note outside the journal may show a diagram or a table of it.
    @Test(arguments: Meanwhile.allCases.filter { $0 != .lockedAndUnlocked && $0 != .rememberedAlready })
    func thePreviewOfAnotherNoteIsMadeAgain(meanwhile: Meanwhile) async throws {
        let journal = try await fixture()
        let session = journal.session
        defer { session.stop() }
        await journal.show(JournalFixture.outside)
        try await markArrives(in: session, meanwhile)
        let revision = session.locks.journalRevision
        session.locks.tick()
        #expect(session.locks.journalRevision > revision && session.openNote?.path == JournalFixture.outside)
        expectQuietTick(session)
    }

    private func fixture() async throws -> JournalFixture {
        let journal = try await JournalFixture()
        try journal.folder.write("Private/One.md", secret)
        try journal.folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        await journal.session.reload()
        _ = try await journal.session.lockFolder("Private")
        try await journal.session.locks.unlock(password: "pw")
        return journal
    }

    private func markArrives(in session: VaultSession, _ meanwhile: Meanwhile) async throws {
        if meanwhile == .anotherCloses { session.openJournal(containing: JournalFixture.entry) }
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Private"), forbidding: [])
        switch meanwhile {
        case .nothing: break
        case .anotherOpens: session.openJournal(containing: JournalFixture.entry)
        case .anotherCloses: #expect(session.closeJournal(containing: JournalFixture.entry))
        case .unlockedAgain: try await session.locks.unlock(password: "pw")
        case .lockedAndUnlocked:
            #expect(session.lockNotes())
            try await session.locks.unlock(password: "pw")
        case .rememberedAlready: session.items.closedJournals = session.vault.closedJournals()
        }
    }

    /// Nothing is left to do: another tick makes no view load again.
    private func expectQuietTick(_ session: VaultSession) {
        let revision = session.locks.journalRevision
        session.locks.tick()
        #expect(session.locks.journalRevision == revision)
    }
}
