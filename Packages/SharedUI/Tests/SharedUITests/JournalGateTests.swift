import EditorKit
import Foundation
@_spi(Testing) import LockKit
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

/// A vault with the protected journal `Trip`, the protected note `Secret.md` outside it, and the notes unlocked.
@MainActor
struct JournalFixture {
    static let entry = "Trip/2026-12-29.md.n62lock"
    static let other = "Trip/2026-12-30.md.n62lock"
    static let outside = "Secret.md.n62lock"
    static let picture = "Trip/attachments/pic.png.n62lock"

    let folder: TempFolder
    let session: VaultSession
    private let services: LockServices

    /// With a `clock` the notes do not lock by themselves, only the journal.
    init(indexed: Bool = false, clock: TestClock? = nil, lockAfter: Int = 60) async throws {
        services = clock.map { lockServices(clock: $0, idle: 0) } ?? lockServices()
        folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n\(secret) [[2026-12-29]]\n")
        try folder.write("Public.md", "# Public\n")
        try folder.write("Trip/2026-12-29.md", "# Day\n\n\(secret)\n")
        try folder.write("Trip/2026-12-30.md", "[[Secret]] \(secret)\n")
        try folder.writeBytes("Trip/attachments/pic.png", imageBytes("a"))
        try folder.write("Trip/attachments/flow.mmd", "flowchart TD\n  \(secret)\n")
        try folder.write("Trip/attachments/table.csv", "\(secret),b\n1,2\n")
        try folder.write("Trip/attachments/common.puml", "title \(secret)\n")
        try folder.writeBytes(
            "Trip/attachments/pad.sketch.png", Array(DrawingFile.embedding(Data(secret.utf8), in: PageImage.png)!))
        session = try await makeLockSession(folder, services: services, indexed: indexed)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try JournalStore(vault: session.vault).create(
            JournalSettings(path: "Trip", lockAfter: lockAfter), forbidding: [])
        _ = try await session.lockFolder("Trip")
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        if indexed { await session.waitForIndex() }
    }

    func secondWindow() async throws -> VaultSession {
        let second = try await makeLockSession(folder, services: services)
        try await second.locks.unlock(password: "pw")
        return second
    }

    func show(_ path: String, in window: VaultSession? = nil) async {
        let window = window ?? session
        window.open(path)
        #expect(await eventually { window.openNote?.path == path })
    }
}

private enum PageImage {
    static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
}

/// Every path that reads protected content stops at a closed journal, although the notes are unlocked (ADR 0015).
@MainActor
@Suite struct JournalGateTests {
    /// The tree, the timeline, the search, the quick switcher, a link, a tab and the history all open a note here.
    @Test func anEntryOfAClosedJournalIsNotOpened() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.open(JournalFixture.entry)
        await session.noteTask?.value
        #expect(session.note == .locked(path: JournalFixture.entry) && session.openNote == nil)
        #expect(!session.canRead(JournalFixture.entry) && session.canRead(JournalFixture.outside))
        await journal.show(JournalFixture.outside)

        session.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry)
        #expect(session.openNote?.text.contains(secret) == true)
    }

    /// The attachment view, the page of the preview and the page of an export load protected files here.
    @Test func anAttachmentOfAClosedJournalIsNotRead() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        #expect(await session.protectedAttachmentContent(at: JournalFixture.picture) == .locked)
        #expect(await session.previewResource(forProtectedAttachment: JournalFixture.picture) == .locked)
        session.openJournal(containing: JournalFixture.entry)
        #expect(await session.protectedAttachmentContent(at: JournalFixture.picture) == .data(Data(imageBytes("a"))))
    }

    @Test func aDiagramAndATableOfAClosedJournalAreNotEmbedded() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        func texts() -> [String: String] {
            PreviewHost.embedFiles(
                in: "![[flow.mmd]]\n\n![[table.csv]]\n", from: "Public.md", index: NoteLinkIndex(root: session.root),
                vault: session.vault, session: session.locks.currentSession
            ).1
        }
        #expect(texts().isEmpty)
        #expect(session.csvHeader(of: "table.csv", isWikilink: true, from: "Public.md") == nil)
        session.openJournal(containing: JournalFixture.entry)
        #expect(texts().count == 2)
        #expect(session.csvHeader(of: "table.csv", isWikilink: true, from: "Public.md") == [secret, "b"])
    }

    @Test func anIncludeFromAClosedJournalIsNotRead() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        let line = "!include Trip/attachments/common.puml"
        let text = "```plantuml\n\(line)\nA -> B\n```\n"
        let closed = await session.diagramIncludes(in: text, notePath: "Public.md")
        #expect(closed[line: line]?.text == nil)
        session.openJournal(containing: JournalFixture.entry)
        let open = await session.diagramIncludes(in: text, notePath: "Public.md")
        #expect(open[line: line]?.text?.contains(secret) == true)
    }

    /// A file that stayed readable in the folder (docs/16) is not behind the gate.
    @Test func aReadableIncludeInAClosedJournalIsRead() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        try journal.folder.write("Trip/attachments/plain.puml", "title readable\n")
        let line = "!include Trip/attachments/plain.puml"
        let text = "```plantuml\n\(line)\nA -> B\n```\n"
        let answers = await session.diagramIncludes(in: text, notePath: "Public.md")
        #expect(answers[line: line]?.text?.contains("readable") == true)
    }

    @Test func aDrawingOfAClosedJournalIsNotOpened() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        #expect(await session.drawingToEdit(at: "Trip/attachments/pad.sketch.png") == nil)
        session.openJournal(containing: JournalFixture.entry)
        #expect(await session.drawingToEdit(at: "Trip/attachments/pad.sketch.png") != nil)
    }

    @Test func aFileOfAClosedJournalIsNotPrinted() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        #expect(!session.canPrintFile(JournalFixture.picture))
        #expect(await session.printableContent(at: JournalFixture.picture) == .locked)
        session.openJournal(containing: JournalFixture.entry)
        #expect(session.canPrintFile(JournalFixture.picture))
        #expect(await session.printableContent(at: JournalFixture.picture) == .content(.image(Data(imageBytes("a")))))
    }

    @Test func aConflictOfAClosedJournalIsNotDecrypted() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        let environment = session.conflictEnvironment()
        #expect(environment.decryptor(for: [JournalFixture.outside]) != nil)
        #expect(environment.decryptor(for: [JournalFixture.entry]) == nil)
        session.openJournal(containing: JournalFixture.entry)
        let decrypt = try #require(environment.decryptor(for: [JournalFixture.entry]))
        #expect(dataContains(try decrypt(try fileBytes(journal.folder, JournalFixture.entry)), secret))
        #expect(session.closeJournal(containing: JournalFixture.entry))
        #expect(throws: (any Error).self) { try decrypt(try fileBytes(journal.folder, JournalFixture.entry)) }
    }

    @Test func theInformationOfAnEntrySaysItIsEncrypted() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        func encryption() throws -> NoteEncryption {
            session.encryption(of: try #require(session.noteInfo(for: JournalFixture.entry)))
        }
        #expect(try encryption() == .encrypted)
        session.openJournal(containing: JournalFixture.entry)
        #expect(try encryption() == .unlocked)
    }

    /// Removing the protection would write the text of a closed journal to the disk.
    @Test func theProtectionOfAClosedJournalIsNotRemoved() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        await #expect(throws: NoteLockFailure.notUnlocked) { try await session.unlockFolderPermanently("Trip") }
        await #expect(throws: NoteLockFailure.notUnlocked) {
            try await session.unlockNotePermanently(JournalFixture.entry)
        }
        #expect(session.isInLockedFolder("Trip") && !journal.folder.exists("Trip/2026-12-29.md"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedJournalIsNotMovedOrTrashedAndARenameHidesItsText() async throws {
        let journal = try await JournalFixture(indexed: true)
        let session = journal.session
        defer { session.stop() }
        for path in ["Trip", JournalFixture.entry] {
            await #expect(throws: RefactorError.closedJournal) {
                _ = try await session.planRefactor(.rename(path: path, name: "New"))
            }
            await #expect(throws: ItemError.closedJournal) { try await session.moveToTrash(path) }
        }
        // The link in the entry is fixed, but the dialog shows nothing of its text.
        let rename = RefactorRequest.rename(path: JournalFixture.outside, name: "Hidden")
        let closed = try await session.planRefactor(rename)
        let edit = try #require(closed.plan.edits.first { $0.path == "Trip/2026-12-30.md" })
        #expect(closed.shownRewrite(of: edit) == nil)
        session.openJournal(containing: JournalFixture.entry)
        let open = try await session.planRefactor(rename)
        #expect(open.shownRewrite(of: try #require(open.plan.edits.first { $0.path == edit.path })) != nil)
    }

    /// Another window closes the journal while the operation waits (for the index, for another transition).
    @Test(.timeLimit(.minutes(1)))
    func aJournalThatClosesDuringTheWaitStopsARename() async throws {
        let journal = try await JournalFixture(indexed: true)
        let session = journal.session
        defer { session.stop() }
        let rename = RefactorRequest.rename(path: JournalFixture.entry, name: "2026-12-28")
        let renamed = "Trip/2026-12-28.md.n62lock"
        func closingMeanwhile(_ work: @escaping @MainActor () async throws -> Void) async {
            let task = Task { try await work() }
            await Task.yield()
            #expect(session.closeJournal(containing: JournalFixture.entry))
            await #expect(throws: RefactorError.closedJournal) { try await task.value }
        }

        session.openJournal(containing: JournalFixture.entry)
        await closingMeanwhile { _ = try await session.planRefactor(rename) }
        session.openJournal(containing: JournalFixture.entry)
        let plan = try await session.planRefactor(rename)
        await closingMeanwhile { try await session.applyRefactor(plan) }
        #expect(journal.folder.exists(JournalFixture.entry) && !journal.folder.exists(renamed))

        // No note links to this one: its rename can be undone.
        session.openJournal(containing: JournalFixture.entry)
        let other = RefactorRequest.rename(path: JournalFixture.other, name: "2026-12-31")
        try await session.applyRefactor(try await session.planRefactor(other))
        #expect(session.lastRefactor != nil)
        await closingMeanwhile { try await session.undoLastRefactor() }
        #expect(!journal.folder.exists(JournalFixture.other) && session.lastRefactor != nil)
    }

    /// Nothing of the journal may be written readable once it is closed, and the protection stays as it was.
    @Test(arguments: [true, false])
    func aJournalThatClosesDuringTheWaitKeepsItsProtection(wholeFolder: Bool) async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        // The folder above the journal is protected on its own, so its mark is the one that is removed.
        try journal.folder.write("Area/Plain.md", secret)
        try journal.folder.write("Area/Log/2026-12-29.md", secret)
        await session.reload()
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Area/Log"), forbidding: [])
        _ = try await session.lockFolder("Area/Log")
        _ = try await session.lockFolder("Area")
        try await session.locks.unlock(password: "pw")
        let entry = "Area/Log/2026-12-29.md.n62lock"
        session.openJournal(containing: entry)

        let task = Task { @MainActor in
            if wholeFolder {
                _ = try await session.unlockFolderPermanently("Area")
            } else {
                _ = try await session.unlockNotePermanently(entry)
            }
        }
        await Task.yield()
        #expect(session.closeJournal(containing: entry))
        await #expect(throws: NoteLockFailure.notUnlocked) { try await task.value }
        #expect(journal.folder.exists(entry) && !journal.folder.exists("Area/Log/2026-12-29.md"))
        #expect(!journal.folder.exists("Area/Plain.md") && session.isInLockedFolder("Area"))
    }

    /// Another window closes the journal while its files are being written readable: it closes when that is done, so
    /// nothing becomes readable after a journal says it is closed.
    @Test(.timeLimit(.minutes(1)))
    func aJournalClosesAfterTheRemovalOfItsProtectionThatRuns() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        let names = (10..<40).map { "Log/2026-12-\($0).md" }
        for name in names { try journal.folder.write(name, secret) }
        await session.reload()
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Log"), forbidding: [])
        _ = try await session.lockFolder("Log")
        try await session.locks.unlock(password: "pw")
        session.openJournal(containing: "Log")
        let gate = session.vault.journalGate
        #expect(gate.isOpen("Log"))

        let task = Task { @MainActor in _ = try await session.unlockFolderPermanently("Log") }
        while !names.contains(where: journal.folder.exists) { await Task.yield() }
        let closed = session.closeJournal(containing: "Log")
        #expect(!closed || names.allSatisfy(journal.folder.exists))
        try await task.value
        #expect(names.allSatisfy(journal.folder.exists))
        #expect(await eventually { !gate.isOpen("Log") })
    }

    /// Which folder an unreadable mark names is not known: every protected folder asks.
    @Test func aDamagedMarkClosesEveryProtectedFolder() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        try journal.folder.write("Private/One.md", secret)
        await session.reload()
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        #expect(session.canRead("Private/One.md.n62lock"))
        try journal.folder.write(".note62/journals/0123456789abcdef0123456789abcdef.json", "{ damaged")
        #expect(!session.canRead("Private/One.md.n62lock") && session.canRead(JournalFixture.outside))
    }
}

/// Opening and closing a journal: who is asked, what is saved first, several windows (ADR 0015).
@MainActor
@Suite struct JournalLockTests {
    @Test func aClosedJournalAsksAlsoWhenTheNotesAreUnlocked() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.open(JournalFixture.entry)
        let panel = UnlockPanelModel(session: session, path: JournalFixture.entry)
        panel.password = "wrong"
        await panel.unlockWithPassword()
        #expect(panel.error != nil && session.isInClosedJournal(JournalFixture.entry))
        #expect(session.locks.state == .unlocked)
        panel.password = "pw"
        await panel.unlockWithPassword()
        #expect(panel.error == nil)
        #expect(await eventually { session.openNote?.path == JournalFixture.entry })
    }

    @Test func unlockingTheNotesOpensNoJournalAndAnEntryOpensOnlyItsOwn() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        try journal.folder.write("Work/2026-01-01.md", secret)
        await session.reload()
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Work"), forbidding: [])
        _ = try await session.lockFolder("Work")
        #expect(session.locks.state == .locked)
        let panel = UnlockPanelModel(session: session, path: JournalFixture.entry)
        panel.password = "pw"
        await panel.unlockWithPassword()
        #expect(session.canRead(JournalFixture.entry) && session.canRead(JournalFixture.outside))
        #expect(!session.canRead("Work/2026-01-01.md.n62lock"))
        session.lockNotes()
        try await session.locks.unlock(password: "pw")
        #expect(session.canRead(JournalFixture.outside) && !session.canRead(JournalFixture.entry))
    }

    @Test func closingSavesTheTextInBothWindowsAndDropsIt() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry)
        await journal.show(JournalFixture.other, in: second)
        let (a, b) = (FakeBuffer(), FakeBuffer())
        try type("first-window", in: first, a)
        try type("second-window", in: second, b)

        #expect(first.closeJournal(containing: JournalFixture.entry))

        #expect(first.openNote == nil && first.note == .locked(path: JournalFixture.entry))
        #expect(second.openNote == nil && second.note == .locked(path: JournalFixture.other))
        #expect(first.locks.state == .unlocked && second.locks.state == .unlocked)
        let key = try #require(first.locks.currentSession)
        #expect(dataContains(try key.decrypt(try fileBytes(journal.folder, JournalFixture.entry)), "first-window"))
        #expect(dataContains(try key.decrypt(try fileBytes(journal.folder, JournalFixture.other)), "second-window"))
        withExtendedLifetime((a, b)) {}
    }

    @Test func aJournalWhoseTextCannotBeSavedStaysOpenInEveryWindowAndSaysSo() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.other)
        await journal.show(JournalFixture.entry, in: second)
        let buffer = FakeBuffer()
        try type("unsaved", in: second, buffer)
        // A folder in place of the file: the write fails.
        try journal.folder.remove(JournalFixture.entry)
        try FileManager.default.createDirectory(
            at: journal.folder.url.appendingPathComponent(JournalFixture.entry), withIntermediateDirectories: true)

        #expect(!first.closeJournal(containing: JournalFixture.entry))

        #expect(second.journalNotClosed && second.openNote?.text.contains("unsaved") == true)
        #expect(first.openNote?.path == JournalFixture.other && first.canRead(JournalFixture.other))
        withExtendedLifetime(buffer) {}
    }

    @Test func lockingTheNotesClosesTheJournalInEveryWindow() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry, in: second)
        #expect(first.lockNotes())
        #expect(second.openNote == nil && !second.canRead(JournalFixture.entry))
        #expect(second.canRead(JournalFixture.outside))
    }

    /// The window that locked has no key any more; locking it again tries the journal of the other one again.
    @Test func lockingAgainClosesAJournalThatStayedOpenInAnotherWindow() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry, in: second)
        let buffer = FakeBuffer()
        let url = journal.folder.url.appendingPathComponent(JournalFixture.entry)
        let aside = journal.folder.url.appendingPathComponent("aside.bin")
        try FileManager.default.moveItem(at: url, to: aside)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try type("late-words", in: second, buffer)
        #expect(first.lockNotes() && second.journalNotClosed && second.canRead(JournalFixture.entry))

        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: aside, to: url)
        #expect(first.lockNotes() && !second.canRead(JournalFixture.entry))
        let key = try #require(second.locks.currentSession)
        #expect(dataContains(try key.decrypt(try fileBytes(journal.folder, JournalFixture.entry)), "late-words"))
        withExtendedLifetime(buffer) {}
    }

    /// The entry is still being decrypted when its journal, or all notes, close again.
    @Test(arguments: [true, false])
    func aNoteThatWasBeingReadIsNotShownAfterTheLock(onlyJournal: Bool) async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.open(JournalFixture.entry)
        session.openJournal(containing: JournalFixture.entry)
        if onlyJournal {
            #expect(session.closeJournal(containing: JournalFixture.entry))
        } else {
            #expect(session.lockNotes())
        }
        await session.noteTask?.value
        #expect(session.openNote == nil && session.note == .locked(path: JournalFixture.entry))
    }

    /// A rename in the other window holds the key when this one locks: the journal closes when it is done.
    @Test func aJournalThatHadToWaitForARenameClosesAfterIt() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry, in: second)
        second.holdLockedKey()
        #expect(first.lockNotes() && second.canRead(JournalFixture.entry))
        second.releaseLockedKey()
        #expect(await eventually { !second.canRead(JournalFixture.entry) && second.openNote == nil })
    }

    /// A synchronization brings the mark of a journal while a note of its folder is open.
    @Test(arguments: [true, false])
    func aMarkThatArrivesClosesTheNoteThatIsOpen(isDamaged: Bool) async throws {
        let (journal, note) = try await noteInAProtectedFolder()
        let session = journal.session
        defer { session.stop() }
        let buffer = FakeBuffer()
        try type("just-typed", in: session, buffer)
        let revision = session.locks.journalRevision
        session.locks.tick()
        #expect(session.openNote?.path == note && session.locks.journalRevision == revision)

        if isDamaged {
            try journal.folder.write(".note62/journals/0123456789abcdef0123456789abcdef.json", "{ damaged")
        } else {
            try JournalStore(vault: session.vault).create(JournalSettings(path: "Private"), forbidding: [])
        }
        session.locks.tick()

        #expect(session.note == .locked(path: note) && session.openNote == nil)
        #expect(session.locks.journalRevision > revision)
        let key = try #require(session.locks.currentSession)
        #expect(dataContains(try key.decrypt(try fileBytes(journal.folder, note)), "just-typed"))
        withExtendedLifetime(buffer) {}
    }

    /// Another journal opens or closes between the arrival of the mark and the next tick.
    @Test(arguments: [true, false])
    func aMarkThatArrivesIsNotForgottenWhenAnotherJournalChanges(opens: Bool) async throws {
        let (journal, note) = try await noteInAProtectedFolder()
        let session = journal.session
        defer { session.stop() }
        if !opens { session.openJournal(containing: JournalFixture.entry) }
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Private"), forbidding: [])
        if opens {
            session.openJournal(containing: JournalFixture.entry)
        } else {
            #expect(session.closeJournal(containing: JournalFixture.entry))
        }
        session.locks.tick()
        #expect(session.note == .locked(path: note) && session.openNote == nil)
        #expect(session.canRead(JournalFixture.entry) == opens)
    }

    @Test func aMarkThatArrivesKeepsTheNoteThatCannotBeSaved() async throws {
        let (journal, note) = try await noteInAProtectedFolder()
        let session = journal.session
        defer { session.stop() }
        let buffer = FakeBuffer()
        try journal.folder.remove(note)
        try FileManager.default.createDirectory(
            at: journal.folder.url.appendingPathComponent(note), withIntermediateDirectories: true)
        try type("unsaved", in: session, buffer)
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Private"), forbidding: [])
        session.locks.tick()
        #expect(session.journalNotClosed && session.openNote?.text.contains("unsaved") == true)
        withExtendedLifetime(buffer) {}
    }

    private func noteInAProtectedFolder() async throws -> (JournalFixture, String) {
        let journal = try await JournalFixture()
        try journal.folder.write("Private/One.md", secret)
        await journal.session.reload()
        _ = try await journal.session.lockFolder("Private")
        try await journal.session.locks.unlock(password: "pw")
        await journal.show("Private/One.md.n62lock")
        return (journal, "Private/One.md.n62lock")
    }

    @Test func aWindowThatGoesAwayLeavesTheJournalOpenWhereItIsShown() async throws {
        let journal = try await JournalFixture()
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        first.openJournal(containing: JournalFixture.entry)
        await journal.show(JournalFixture.entry)
        second.lockNotesOfClosingWindow()
        second.stop()
        #expect(first.openNote?.path == JournalFixture.entry && first.canRead(JournalFixture.entry))
        first.stop()
        let third = try await journal.secondWindow()
        defer { third.stop() }
        #expect(!third.canRead(JournalFixture.entry))
    }

    @Test func anOpenJournalStaysOpenWhenItsFolderIsRenamed() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: JournalFixture.entry)
        session.remapLockedFolders([(from: "Trip", to: "Journey")])
        try JournalStore(vault: session.vault).move(from: "Trip", to: "Journey")
        #expect(session.canRead("Journey/2026-12-29.md.n62lock"))
    }

    private func type(_ text: String, in window: VaultSession, _ buffer: FakeBuffer) throws {
        let note = try #require(window.openNote)
        note.editor.attach(buffer)
        buffer.type(text, in: note)
    }
}
