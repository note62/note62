import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A mark of a protected folder that cannot be read is not the same as no mark (docs/16).
@MainActor
@Suite struct ProtectionMarkTests {
    private let captured = Date(timeIntervalSince1970: 1_797_586_200)

    private func marks(_ folder: TempFolder) -> URL { folder.url.appending(path: ".note62/locked-folders") }

    /// Every mark becomes a placeholder of iCloud, or loses its content.
    private func loseMarks(_ folder: TempFolder, asPlaceholder: Bool = true) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: marks(folder).path) {
            let file = marks(folder).appending(path: name)
            if asPlaceholder {
                try FileManager.default.removeItem(at: file)
                try Data().write(to: marks(folder).appending(path: CloudPlaceholder.name(for: name)))
            } else {
                try Data("not json".utf8).write(to: file)
            }
        }
    }

    /// The mark of a folder that is not in the vault: it could be of any folder in another spelling.
    private func addUnclearMark(_ folder: TempFolder) throws -> URL {
        try FileManager.default.createDirectory(at: marks(folder), withIntermediateDirectories: true)
        let mark = marks(folder).appending(path: "." + JournalStore.identifier(for: "Gone") + ".json.icloud")
        try Data().write(to: mark)
        return mark
    }

    private func protected(_ name: String) async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        try folder.write(name + "/Kept.md", "# Kept\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder(name)
        return (folder, session)
    }

    private func isEncrypted(_ path: String, in folder: TempFolder) throws -> Bool {
        let data = try Data(contentsOf: folder.url.appending(path: path))
        return path.hasSuffix(".n62lock") && (try? LockedFile.keyID(of: data)) != nil
    }

    // MARK: - The folder is recognized by the name of its mark

    @Test(arguments: [true, false])
    func whatComesIntoAProtectedInboxStaysEncrypted(asPlaceholder: Bool) async throws {
        let (folder, session) = try await protected("Inbox")
        defer { session.stop() }
        try loseMarks(folder, asPlaceholder: asPlaceholder)
        let shared = try await session.captureWebClip(
            ShareClip(title: "Shared", text: "synthetic-shared", captured: captured), id: "one")
        #expect(try isEncrypted(shared, in: folder))
        let quick = try await session.captureToInbox("synthetic-quick", fallbackTitle: "Quick note")
        #expect(try isEncrypted(quick.path, in: folder))
        await #expect(throws: QuickCaptureError.locked) { try await session.captureTask("synthetic-task") }
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
        #expect(!session.isProtectionUnclear)
    }

    @Test func filesAndEntriesOfAProtectedJournalStayEncrypted() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        try loseMarks(folder)
        let entry = try await session.createJournalEntry(
            in: "Diary", on: try #require(JournalDate("2026-12-29")), text: "synthetic-entry")
        #expect(try isEncrypted(entry.path, in: folder))
        #expect(await session.journalList().journals.filter(\.isProtected).map(\.path) == ["Diary"])
        let source = try TempFolder()
        try source.write("report.pdf", "%PDF synthetic-file")
        let clip = ShareClip(
            place: .folder("Diary"), vault: session.vault.id, files: [ShareClipFile(path: "0/report.pdf")],
            captured: captured)
        await #expect(throws: QuickCaptureError.locked) {
            try await session.captureWebClip(
                clip, attachments: [.file(source.url.appending(path: "report.pdf"))], id: "file")
        }
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
    }

    @Test func theNameStaysOutOfTheSharedContainer() async throws {
        let (folder, session) = try await protected("Private")
        defer { session.stop() }
        try folder.write("Work/A.md", "# A\n")
        await session.reload()
        try loseMarks(folder)
        let container = try TempFolder()
        session.writeSharePlaces(to: container.url)
        let folders = try #require(SharePlaces.load(from: container.url)).folders
        #expect(folders.contains("Work"))
        #expect(!folders.contains("Private"))
    }

    /// The marks are lost before the vault is opened, when its folders are not known yet.
    @Test func aVaultOpenedWithoutTheMarkKnowsTheFolder() async throws {
        let (folder, first) = try await protected("Private")
        first.stop()
        try loseMarks(folder)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(session.lockedFolders == ["Private"])
        #expect(!session.isProtectionUnclear)
    }

    @Test(arguments: [true, false])
    func theProtectionCanBeRemoved(asPlaceholder: Bool) async throws {
        let (folder, session) = try await protected("Private")
        defer { session.stop() }
        try loseMarks(folder, asPlaceholder: asPlaceholder)
        _ = try await session.locks.unlock(password: "pw")
        _ = try await session.unlockFolderPermanently("Private")
        #expect(session.lockedFolders.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: marks(folder).path).isEmpty)
        #expect(!filesContaining("# Kept", below: folder.url).isEmpty)
    }

    /// The attachments of a note at the top of the vault lie in a folder, which can be a protected one.
    @Test func anAttachmentOfANoteAtTheTopFollowsTheFolderItGoesTo() async throws {
        let (folder, session) = try await protected("attachments")
        defer { session.stop() }
        try folder.write("Top.md", "# Top\n")
        try loseMarks(folder)
        let source = AttachmentSource.image(Data("synthetic-top".utf8), fileExtension: "png")
        #expect(session.storeAttachments([source], forNote: "Top.md").count == 1)
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
    }

    // MARK: - It is not known which folder the mark is of

    @Test func nothingIsWrittenIntoAFolderUntilItIsKnown() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/A.md", "# A\n")
        try folder.write("Work/B.md", "# B\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let mark = try addUnclearMark(folder)
        let refusal = QuickCaptureError.failed(message: VaultSession.unclearProtectionMessage)
        await #expect(throws: refusal) { try await session.captureToInbox("synthetic-a", fallbackTitle: "Quick note") }
        await #expect(throws: refusal) { try await session.captureTask("synthetic-b") }
        await #expect(throws: refusal) {
            try await session.capturePhoto(Data("synthetic-c".utf8), fileExtension: "png", title: "Photo")
        }
        #expect(
            session.storeAttachments([.image(Data("synthetic-d".utf8), fileExtension: "png")], forNote: "Work/B.md")
                == [])
        #expect(session.attachmentFailure?.message == VaultSession.unclearProtectionMessage)
        await #expect(throws: NoteIntentFailure.protectionUnclear) { try await session.intentAddToInbox("synthetic-e") }
        #expect(session.writeRefusal == nil)
        #expect(await session.createNote(named: "New", in: "Work", text: "synthetic-f") == nil)
        #expect(session.writeRefusal == VaultSession.unclearProtectionMessage)
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
        let container = try TempFolder()
        session.writeSharePlaces(to: container.url)
        #expect(SharePlaces.load(from: container.url)?.folders == [])
        #expect(
            session.storeAttachments([.image(Data("synthetic-h".utf8), fileExtension: "png")], forNote: "Top.md") == [])
        #expect(session.storeDrawingCopy(Data("synthetic-i".utf8), of: "Work/A.sketch.png") == nil)
        // A file that is not a note, too.
        await #expect(throws: refusal) {
            try await session.writeCapturedNote(
                title: "Table", text: "synthetic-g", folder: "Work", fileExtension: "csv", encrypting: false)
        }
        #expect(filesContaining("synthetic-", below: folder.url).isEmpty)
        // The top of the vault is never a protected folder.
        #expect(await session.createNote(named: "Top", text: "top") == "Top.md")

        try FileManager.default.removeItem(at: mark)
        #expect(try await session.captureToInbox("known", fallbackTitle: "Quick note").path == "Inbox/known.md")
        #expect(!session.isProtectionUnclear)
    }

    @Test func aSharedItemWaitsIsSaidOnceAndIsStoredLater() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let mark = try addUnclearMark(folder)
        let group = try TempFolder()
        let mailbox = ShareClipMailbox(directory: group.url.appending(path: ShareClip.folderName))
        try mailbox.submit(ShareClip(title: "Shared", text: "synthetic-shared", captured: Date()))
        let intake = ShareClipIntake(mailbox: mailbox, retryDelay: .milliseconds(50), writer: { session })
        #expect(await intake.drain().kept == 1)
        #expect(session.writeRefusal != nil)
        session.writeRefusal = nil
        #expect(await intake.drain().kept == 1)
        #expect(session.writeRefusal == nil)
        #expect(filesContaining("synthetic-shared", below: folder.url).isEmpty)

        // Nothing asks again: the intake does it by itself.
        try FileManager.default.removeItem(at: mark)
        for _ in 0..<200 where !mailbox.pending().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(mailbox.pending().isEmpty)
        #expect(filesContaining("synthetic-shared", below: folder.url).count == 1)
    }

    // MARK: - A vault that was removed

    private func leftovers(vault: UUID, in group: TempFolder) throws -> TaskCheckMailbox {
        try SharePlaces(vault: vault, folders: ["Old project"]).save(to: group.url)
        let mailbox = TaskCheckMailbox(directory: group.url.appending(path: TaskCheck.folderName))
        for id in [vault, UUID()] {
            try mailbox.submit(
                TaskCheck(vaultID: id, path: "A.md", note: nil, line: 0, source: "- [ ] task", tapped: captured))
        }
        return mailbox
    }

    @Test func aForgottenVaultLeavesNothingInTheSharedContainer() throws {
        let group = try TempFolder()
        let vault = UUID()
        let mailbox = try leftovers(vault: vault, in: group)
        SharedLeftovers.remove(of: [vault], remembered: [UUID()], in: group.url)
        #expect(SharePlaces.load(from: group.url) == nil)
        #expect(try mailbox.pending().map { try mailbox.read($0).vaultID }.contains(vault) == false)
        #expect(mailbox.pending().count == 1)
    }

    @Test func aVaultThatIsOnlyOutOfReachKeepsItsChecks() throws {
        let group = try TempFolder()
        let vault = UUID()
        let mailbox = try leftovers(vault: vault, in: group)
        SharedLeftovers.remove(of: [vault], remembered: [vault], in: group.url)
        #expect(SharePlaces.load(from: group.url) == nil)
        #expect(mailbox.pending().count == 2)
    }

    /// What was dictated to a shortcut on a locked device, one record for each of `vaults`.
    private func dictated(for vaults: [UUID], in group: TempFolder) throws -> IntentRecordMailbox {
        let mailbox = IntentRecordMailbox(directory: group.url.appending(path: IntentRecord.folderName))
        for vault in vaults { try mailbox.submit(IntentRecord(vaultID: vault, kind: .inbox, text: "synthetic")) }
        return mailbox
    }

    private func waiting(_ mailbox: IntentRecordMailbox) throws -> [UUID] {
        try mailbox.pending().map { try mailbox.read($0).vaultID }
    }

    @Test func whatAShortcutLeftGoesOnlyWithItsRemovedVault() throws {
        let group = try TempFolder()
        let (removed, unreachable, other) = (UUID(), UUID(), UUID())
        let mailbox = try dictated(for: [removed, unreachable, other], in: group)
        let entry = try #require(try mailbox.pending().first { try mailbox.read($0).vaultID == removed })
        try mailbox.markDone(entry, note: "1")
        SharedLeftovers.remove(of: [unreachable], remembered: [removed, unreachable, other], in: group.url)
        #expect(try waiting(mailbox).count == 3)
        SharedLeftovers.remove(of: [removed], remembered: [unreachable, other], in: group.url)
        #expect(try Set(waiting(mailbox)) == [unreachable, other])
        // Nor the mark that said how far it was written.
        #expect(try FileManager.default.contentsOfDirectory(atPath: mailbox.directory.path).count == 2)
    }

    /// The vault takes the ID of its server: its old ID leaves the list, the vault does not.
    @Test func whatAShortcutLeftFollowsTheNewIDOfItsVault() throws {
        let group = try TempFolder()
        let (old, new, other) = (UUID(), UUID(), UUID())
        let mailbox = try dictated(for: [old, other, old], in: group)
        let before = mailbox.pending()
        try mailbox.markDone(before[0], note: "1")
        try group.write(IntentRecord.folderName + "/broken.json", "{")
        // It cannot be written: that is said, and nothing is lost.
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: mailbox.directory.path)
        #expect(throws: (any Error).self) { try SharedLeftovers.move(from: old, to: new, in: group.url) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mailbox.directory.path)
        #expect(try before.map { try mailbox.read($0).vaultID }.filter { $0 == old }.count == 2)
        try SharedLeftovers.move(from: old, to: new, in: group.url)
        SharedLeftovers.remove(of: [old], remembered: [new, other], in: group.url)
        // The same records in the same order: the identity becomes the one of the note, the mark stays.
        #expect(mailbox.pending().filter { $0.name != "broken.json" } == before)
        #expect(try before.map { try mailbox.read($0).vaultID }.filter { $0 == new }.count == 2)
        #expect(try before.map { try mailbox.read($0).vaultID }.contains(other))
        #expect(mailbox.doneNote(for: before[0]) == "1")
    }
}
