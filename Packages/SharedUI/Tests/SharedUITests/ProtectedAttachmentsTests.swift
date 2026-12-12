import Foundation
@_spi(Testing) import LockKit
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

private let marker = "pixel-marker-0451"

/// Bytes that look like an image to a search for `marker` (the bytes of a real file are not needed).
private func imageBytes(_ extra: String = "") -> [UInt8] {
    [0x89, 0x50, 0x4E, 0x47] + Array((marker + extra).utf8) + Array(repeating: 7, count: 64)
}

/// PreviewKit does not depend on LockKit, so it spells the suffix itself: the two must not drift apart.
@Suite struct ProtectedSuffixTests {
    @Test func thePreviewAndTheFormatAgreeOnTheSuffix() {
        #expect(protectedAttachmentSuffix == "." + LockedFile.pathExtension)
    }
}

@MainActor
@Suite struct ProtectedAttachmentsTests {
    private func folder(shared: Bool = false) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n\(secret)\n\n![[pic.png]]\n\nvedle ![](attachments/chart.png)\n")
        try folder.write("Other.md", "# Other\n\nnic\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        try folder.writeBytes("attachments/chart.png", imageBytes("b"))
        if shared { try folder.write("Public.md", "# Public\n\n![[chart.png]]\n") }
        return folder
    }

    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    // MARK: - Protecting

    @Test func anAttachmentOnlyTheNoteUsesIsEncryptedInPlace() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.exclusive == ["attachments/chart.png", "attachments/pic.png"])
        #expect(plan.shared.isEmpty)

        let report = try await session.lockNote("Secret.md")
        #expect(report.protected.sorted() == ["attachments/chart.png.n62lock", "attachments/pic.png.n62lock"])
        #expect(!folder.exists("attachments/pic.png") && !folder.exists("attachments/chart.png"))
        let locked = try fileBytes(folder, "attachments/pic.png.n62lock")
        #expect(locked.starts(with: Data("N62LOCK 1".utf8)))
        // Nothing readable of the attachment or the note is left anywhere in the vault.
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(filesContaining(secret, below: folder.url).isEmpty)
    }

    @Test func theEncryptedAttachmentOpensWithTheKeyAndIsIntact() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        // `lockNote` locked the session (docs/16): the attachment is a placeholder until it is unlocked again.
        #expect(await session.protectedAttachmentContent(at: "attachments/pic.png.n62lock") == .locked)
        try await session.locks.unlock(password: "pw")
        guard case .data(let bytes) = await session.protectedAttachmentContent(at: "attachments/pic.png.n62lock") else {
            Issue.record("the attachment does not open")
            return
        }
        #expect(bytes == Data(imageBytes("a")))
        // A plain file and a note are not "protected attachments".
        #expect(await session.protectedAttachmentContent(at: "Other.md") == .failed)
        #expect(await session.protectedAttachmentContent(at: "Secret.md.n62lock") == .failed)
    }

    @Test func theJournalRecordsThePathsAndNoContent() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try #require(journal.records().first)
        #expect(journal.records().count == 1)
        #expect(record.kind == .transition && record.direction == .lock && record.device == "mac-test")
        let pairs = Set(record.items.map { "\($0.from)>\($0.to)|\($0.mode.rawValue)|\($0.isAttachment)" })
        #expect(
            pairs == [
                "Secret.md>Secret.md.n62lock|inPlace|false",
                "attachments/pic.png>attachments/pic.png.n62lock|inPlace|true",
                "attachments/chart.png>attachments/chart.png.n62lock|inPlace|true",
            ])
        // The finished transition has no in-flight mark, and the record file holds no text of the note.
        #expect(journal.pending().isEmpty)
        let raw = try fileBytes(folder, ".note62/lock-journal/" + LockJournalStorage.fileName(for: record))
        #expect(!dataContains(raw, secret) && !dataContains(raw, marker))
    }

    @Test func aSharedAttachmentGetsAnEncryptedCopyAndTheNoteLinksToIt() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.exclusive == ["attachments/pic.png"])
        #expect(plan.shared == [SharedAttachment(path: "attachments/chart.png", notes: ["Public.md"])])

        let report = try await session.lockNote("Secret.md", sharedAttachments: .copy)
        #expect(report.copies == ["attachments/chart-2.png.n62lock"])
        // The other note keeps its readable attachment, untouched.
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(imageBytes("b")))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Public.md"), encoding: .utf8).contains(
                "![[chart.png]]"))
        #expect(folder.exists("attachments/chart-2.png.n62lock"))
        #expect(!folder.exists("attachments/pic.png"))
        // The protected note links to the copy now.
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let text = try #require(session.openNote).text
        #expect(text.contains("![](attachments/chart-2.png)"))
        #expect(text.contains("![[pic.png]]"))
        #expect(!text.contains("chart.png)"))
        let record = try #require(LockJournalStorage(vaultRoot: folder.url).records().first)
        #expect(record.items.contains { $0.mode == .copy && $0.from == "attachments/chart.png" })
    }

    @Test func keepingASharedAttachmentReadableChangesNothingForIt() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        let report = try await session.lockNote("Secret.md", sharedAttachments: .keepReadable)
        #expect(report.keptReadable == ["attachments/chart.png"] && report.copies.isEmpty)
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(imageBytes("b")))
        #expect(folder.exists("attachments/pic.png.n62lock"))
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        #expect(try #require(session.openNote).text.contains("![](attachments/chart.png)"))
    }

    @Test func aLinkWithAFragmentAndAnEncodedNameKeepsEverythingButTheName() {
        #expect(
            AttachmentProtection.replacingFileName(
                in: "attachments/a b.pdf#page=2", with: "a b-2.pdf", percentEncoded: false)
                == "attachments/a b-2.pdf#page=2")
        #expect(
            AttachmentProtection.replacingFileName(in: "attachments/a%20b.png", with: "a b-2.png", percentEncoded: true)
                == "attachments/a%20b-2.png")
        #expect(AttachmentProtection.replacingFileName(in: "x.png", with: "y.png", percentEncoded: false) == "y.png")
    }

    @Test func anAttachmentOverTheLimitStaysAndIsReported() async throws {
        let folder = try folder()
        let big = folder.url.appendingPathComponent("attachments/big.mov")
        try Data(count: LockedAttachment.maximumPlainSize + 1).write(to: big)
        try folder.write("Secret.md", "# Secret\n\n\(secret)\n\n![[big.mov]] ![[pic.png]]\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.tooLarge == ["attachments/big.mov"] && plan.exclusive == ["attachments/pic.png"])
        let report = try await session.lockNote("Secret.md")
        #expect(report.issues == [AttachmentIssue(path: "attachments/big.mov", reason: .tooLarge)])
        #expect(folder.exists("attachments/big.mov") && !folder.exists("attachments/big.mov.n62lock"))
        #expect(folder.exists("attachments/pic.png.n62lock"))
        #expect(folder.exists("Secret.md.n62lock"))
    }

    @Test func nothingIsChangedWhenTheJournalCannotBeWritten() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // A file where the journal folder should be.
        try folder.write(".note62/lock-journal", "in the way")
        await #expect(throws: NoteLockFailure.failed("the transition journal cannot be written")) {
            try await session.lockNote("Secret.md")
        }
        #expect(folder.exists("Secret.md") && folder.exists("attachments/pic.png"))
        #expect(!folder.exists("Secret.md.n62lock") && !folder.exists("attachments/pic.png.n62lock"))
    }

    @Test func protectingAFolderEncryptsTheAttachmentsOfAllItsNotes() async throws {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n\(secret) ![[one.png]]\n")
        try folder.write("Private/Deep/Two.md", "# Two\n\n![[two.png]] ![[one.png]]\n")
        try folder.writeBytes("Private/attachments/one.png", imageBytes("1"))
        try folder.writeBytes("Private/Deep/attachments/two.png", imageBytes("2"))
        try folder.write("Plain.md", "# Plain\n")
        let session = try await start(folder)
        defer { session.stop() }
        let result = try await session.lockFolder("Private")
        #expect(result.failures.isEmpty)
        #expect(
            Set(result.attachments.protected) == [
                "Private/attachments/one.png.n62lock", "Private/Deep/attachments/two.png.n62lock",
            ])
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    // MARK: - Unprotecting

    @Test func unprotectingDecryptsTheAttachmentsAgain() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let report = try await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(Set(report.released) == ["attachments/pic.png", "attachments/chart.png"])
        #expect(try fileBytes(folder, "attachments/pic.png") == Data(imageBytes("a")))
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(imageBytes("b")))
        #expect(!folder.exists("attachments/pic.png.n62lock") && !folder.exists("Secret.md.n62lock"))
        let records = LockJournalStorage(vaultRoot: folder.url).records()
        #expect(Set(records.compactMap(\.direction)) == [.lock, .unlock] && records.count == 2)
    }

    @Test func anAttachmentAnotherProtectedNoteUsesStaysEncrypted() async throws {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![[pic.png]] ![[one.png]]\n")
        try folder.write("Private/Two.md", "# Two\n\n![[pic.png]]\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        try folder.writeBytes("Private/attachments/one.png", imageBytes("o"))
        let session = try await start(folder)
        defer { session.stop() }
        let locked = try await session.lockFolder("Private")
        #expect(
            Set(locked.attachments.protected) == [
                "Private/attachments/pic.png.n62lock", "Private/attachments/one.png.n62lock",
            ])
        try await session.locks.unlock(password: "pw")
        let first = try await session.unlockNotePermanently("Private/One.md.n62lock")
        #expect(first.released == ["Private/attachments/one.png"], "\(first)")
        #expect(folder.exists("Private/attachments/pic.png.n62lock") && !folder.exists("Private/attachments/pic.png"))
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
        let second = try await session.unlockNotePermanently("Private/Two.md.n62lock")
        #expect(second.released == ["Private/attachments/pic.png"])
        #expect(try fileBytes(folder, "Private/attachments/pic.png") == Data(imageBytes("a")))
    }

    @Test func nothingIsReleasedWhenAnotherProtectedNoteCannotBeRead() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        try folder.write("Broken.md.n62lock", "N62LOCK 1\nnot a container\n")
        await session.reload()
        let report = try await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(report.released.isEmpty)
        #expect(report.issues.contains { $0.path == "Broken.md.n62lock" && $0.reason == .noteUnreadable })
        #expect(folder.exists("attachments/pic.png.n62lock"))
        #expect(folder.exists("Secret.md"))
    }

    // MARK: - Adding attachments

    @Test func anAttachmentPastedIntoAProtectedNoteIsStoredEncrypted() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        // The keys are enough: no unlocking is needed to store it.
        let stored = session.storeAttachments(
            [.image(Data(imageBytes("new")), fileExtension: "png")], forNote: "Secret.md.n62lock")
        let path = try #require(stored.first)
        #expect(path.hasPrefix("attachments/Secret-") && path.hasSuffix(".png"))
        let bytes = try fileBytes(folder, path + ".n62lock")
        #expect(bytes.starts(with: Data("N62LOCK 1".utf8)))
        #expect(!folder.exists(path))
        #expect(filesContaining(marker + "new", below: folder.url).isEmpty)
        // The link says the plain name, which is what keeps working after the protection is removed.
        let link = try #require(
            session.attachmentLinks(
                for: [.image(Data(imageBytes("n2")), fileExtension: "png")], inNote: "Secret.md.n62lock"))
        #expect(link.hasPrefix("![[Secret-") && link.hasSuffix(".png]]") && !link.contains("n62lock"))
        #expect(session.root.item(at: path + ".n62lock")?.isProtectedAttachment == true)
    }

    @Test func aFileDroppedOnAProtectedFolderIsEncrypted() async throws {
        let folder = try lockNotesFolder()
        let outside = try TempFolder()
        try outside.writeBytes("drop.png", imageBytes("drop"))
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        let stored = session.importFiles([outside.url.appendingPathComponent("drop.png")], intoFolder: "Private")
        #expect(stored == ["Private/drop.png"])
        #expect(folder.exists("Private/drop.png.n62lock") && !folder.exists("Private/drop.png"))
        #expect(filesContaining(marker + "drop", below: folder.url).isEmpty)
        // The same name again gets a number: the plain name counts as taken.
        let again = session.importFiles([outside.url.appendingPathComponent("drop.png")], intoFolder: "Private")
        #expect(again == ["Private/drop-2.png"])
    }

    @Test func anAttachmentOverTheLimitIsRefusedForAProtectedNote() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        let stored = session.storeAttachments(
            [.image(Data(count: LockedAttachment.maximumPlainSize + 1), fileExtension: "png")],
            forNote: "Secret.md.n62lock")
        #expect(stored.isEmpty)
        #expect(session.attachmentFailure != nil)
        #expect(
            !folder.exists("attachments")
                || ((try? FileManager.default.contentsOfDirectory(
                    atPath: folder.url.appendingPathComponent("attachments").path
                ).filter { $0.hasPrefix("Secret-") }) ?? []).isEmpty)
    }

    // MARK: - Links

    @Test func protectedAttachmentsAreFoundByTheirPlainName() throws {
        let tree = TreeItem(
            id: "", name: "v", kind: .folder,
            children: [
                TreeItem(
                    id: "attachments", name: "attachments", kind: .folder,
                    children: [
                        TreeItem(id: "attachments/pic.png.n62lock", name: "pic.png.n62lock", kind: .attachment),
                        TreeItem(id: "attachments/a.pdf", name: "a.pdf", kind: .attachment),
                    ]),
                TreeItem(id: "N.md", name: "N.md", kind: .note),
            ])
        let index = NoteLinkIndex(root: tree)
        #expect(index.resolveAttachment("pic.png", from: "N.md")?.path == "attachments/pic.png.n62lock")
        #expect(
            index.resolveAttachment(linkTarget: "attachments/pic.png", from: "N.md")?.path
                == "attachments/pic.png.n62lock")
        #expect(
            index.resolveAttachment(linkTarget: "../attachments/pic.png", from: "x/N.md")?.path
                == "attachments/pic.png.n62lock")
        // The page gets the plain name; it serves the encrypted twin.
        let targets = index.targets(from: "N.md")
        #expect(targets["pic.png"]?.path == "attachments/pic.png")
        #expect(targets["attachments/pic.png"]?.path == "attachments/pic.png")
        #expect(targets["pic.png.n62lock"] == nil)
        #expect(tree.item(at: "attachments/pic.png.n62lock")?.attachmentKind == .image)
        #expect(tree.fileNames.contains("pic.png") && tree.fileNames.contains("pic.png.n62lock"))
    }
}

extension ProtectedAttachmentsTests {
    // MARK: - Recovery

    @Test func aTransitionInterruptedAfterTheRecordIsCompletedAtTheNextStart() async throws {
        let folder = try folder()
        // The state a crash leaves: the record and the in-flight mark exist, the attachment is half encrypted.
        let key = try { () -> LockPublicKey in
            let probe = try VaultSession.makeTestKey(folder)
            return probe
        }()
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: "attachments/pic.png", to: "attachments/pic.png.n62lock", isAttachment: true)],
            device: "mac-test")
        try journal.beginPending(record)
        try Data("N62LOCK 1\ntruncated".utf8).write(
            to: folder.url.appendingPathComponent("attachments/pic.png.n62lock"))
        _ = key

        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        // `start()` already ran the recovery.
        #expect(!folder.exists("attachments/pic.png"))
        let locked = try fileBytes(folder, "attachments/pic.png.n62lock")
        #expect((try LockedFile.keyID(of: locked)) == key.kid)
        #expect(journal.pending().isEmpty)
        #expect(journal.records().map(\.id) == [record.id], "the record reaches the synchronized journal")
        try await session.locks.unlock(password: "pw")
        guard case .data(let bytes) = await session.protectedAttachmentContent(at: "attachments/pic.png.n62lock") else {
            Issue.record("the recovered attachment does not open")
            return
        }
        #expect(bytes == Data(imageBytes("a")))
    }

    @Test func aHalfWrittenUnlockIsRolledBackWithoutTheKey() async throws {
        let folder = try folder()
        let first = try await start(folder)
        try await first.lockNote("Secret.md")
        first.stop()
        let locked = try fileBytes(folder, "attachments/pic.png.n62lock")
        // The crash left the plain file next to the encrypted one.
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "attachments/pic.png.n62lock", to: "attachments/pic.png", isAttachment: true)],
            device: "mac-test")
        try journal.beginPending(record)

        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(!folder.exists("attachments/pic.png"), "no readable file stays when the key is not there")
        #expect(try fileBytes(folder, "attachments/pic.png.n62lock") == locked)
        #expect(journal.pending().isEmpty)
    }

    @Test func aFinishedEncryptionIsVerifiedBeforeThePlainFileGoes() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // Both files exist and the encrypted one is the real one: with the key it is proven and the plain one removed.
        let key = try session.locks.publicKey()
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let encrypted = try LockedFile.encrypt(Data(imageBytes("a")), to: key)
        try encrypted.write(to: folder.url.appendingPathComponent("attachments/pic.png.n62lock"))
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: "attachments/pic.png", to: "attachments/pic.png.n62lock", isAttachment: true)],
            device: "mac-test")
        try session.lockJournal.beginPending(record)
        await session.recoverLockTransitions()
        #expect(!folder.exists("attachments/pic.png"))
        #expect(try fileBytes(folder, "attachments/pic.png.n62lock") == encrypted, "the proven file is kept as it is")
        #expect(session.lockJournal.pending().isEmpty)
    }

    // MARK: - Recovery never removes what the transition did not create

    private func lockRecord(_ direction: LockJournalRecord.Direction) throws -> LockJournalRecord {
        let plain = "attachments/pic.png"
        let item =
            direction == .lock
            ? LockJournalRecord.Item(from: plain, to: plain + ".n62lock", isAttachment: true)
            : .init(from: plain + ".n62lock", to: plain, isAttachment: true)
        return try LockJournalRecord.transition(direction, items: [item], device: "mac-test")
    }

    @Test func anEncryptedFileFromAnotherDeviceIsKeptWhenALockWasInterrupted() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // `pic.png.n62lock` came from another device before the lock began: it is not ours to remove.
        let foreign = Array("N62LOCK 1\nforeign".utf8)
        try folder.writeBytes("attachments/pic.png.n62lock", foreign)
        try session.lockJournal.beginPending(try lockRecord(.lock), existingTargets: ["attachments/pic.png.n62lock"])

        await session.recoverLockTransitions()
        #expect(try fileBytes(folder, "attachments/pic.png.n62lock") == Data(foreign))
        #expect(try fileBytes(folder, "attachments/pic.png") == Data(imageBytes("a")))
        #expect(session.lockJournal.pending().isEmpty)
        #expect(session.attachmentFailure?.name == "pic.png.n62lock")
    }

    @Test func aNewerReadableFileTheUnlockRefusedToReplaceIsKeptByTheRecovery() async throws {
        let folder = try folder()
        let first = try await start(folder)
        try await first.lockNote("Secret.md")
        first.stop()
        let encrypted = try fileBytes(folder, "attachments/pic.png.n62lock")
        // The unlock found `pic.png` (newer text, `destinationExists`); the app ended before the mark was cleared.
        try folder.writeBytes("attachments/pic.png", imageBytes("newer"))
        let journal = LockJournalStorage(vaultRoot: folder.url)
        try journal.beginPending(try lockRecord(.unlock), existingTargets: ["attachments/pic.png"])

        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(try fileBytes(folder, "attachments/pic.png") == Data(imageBytes("newer")))
        #expect(try fileBytes(folder, "attachments/pic.png.n62lock") == encrypted)
        #expect(journal.pending().isEmpty)
    }

    @Test func aTransitionThatIsRunningIsNotARecoveryCase() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try folder.writeBytes("attachments/pic.png.n62lock", Array("N62LOCK 1\ntruncated".utf8))
        try session.lockJournal.beginPending(try lockRecord(.lock))

        session.locks.runningTransitions = 1  // a lock job of this session writes its marks right now
        await session.recoverLockTransitions()
        #expect(session.lockJournal.pending().count == 1)
        #expect(folder.exists("attachments/pic.png"))
        session.locks.runningTransitions = 0
        await session.recoverLockTransitions()
        #expect(session.lockJournal.pending().isEmpty)
    }

    @Test func aTransitionWaitsForARecoveryThatIsGoingOn() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // A recovery that has not finished yet (held open by the test).
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        session.locks.recovery = Task { for await _ in gate { break } }
        let locking = Task { try await session.lockNote("Secret.md") }
        for _ in 0..<20 { await Task.yield() }
        #expect(!folder.exists("Secret.md.n62lock"), "the lock has not started while the recovery runs")
        #expect(session.locks.runningTransitions == 0)

        release.yield()
        let report = try await locking.value
        session.locks.recovery = nil
        #expect(report.issues.isEmpty)
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
    }

    // MARK: - Reference-style links

    @Test func theDefinitionsOfReferenceLinksCountAsLinksToTheirAttachments() async throws {
        let folder = try TempFolder()
        try folder.write(
            "Ref.md",
            """
            # Ref

            ![scan][pic] and ![short][] and [doc] and [web] and a note[^1].

            [pic]: attachments/pic.png
            [short]: attachments/chart.png "title"
            [doc]: <attachments/my doc.pdf>
            [web]: https://example.com/a.png
            [^1]: see the text.
            """)
        try folder.write("Public.md", "![x][c]\n\n[c]: attachments/chart.png\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        try folder.writeBytes("attachments/chart.png", imageBytes("b"))
        try folder.writeBytes("attachments/my doc.pdf", imageBytes("d"))
        let session = try await start(folder)
        defer { session.stop() }

        let plan = await session.attachmentPlan(forLocking: ["Ref.md"])
        #expect(Set(plan.exclusive) == ["attachments/pic.png", "attachments/my doc.pdf"])
        #expect(plan.shared == [SharedAttachment(path: "attachments/chart.png", notes: ["Public.md"])])

        let report = try await session.lockNote("Ref.md", sharedAttachments: .copy)
        #expect(Set(report.protected) == ["attachments/pic.png.n62lock", "attachments/my doc.pdf.n62lock"])
        #expect(report.copies == ["attachments/chart-2.png.n62lock"])
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
        // The definition now names the copy, with the rest of the line as it was.
        try await session.locks.unlock(password: "pw")
        session.open("Ref.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let text = try #require(session.openNote).text
        #expect(text.contains("[short]: attachments/chart-2.png \"title\""))
        #expect(text.contains("[doc]: <attachments/my%20doc.pdf>") || text.contains("[doc]: <attachments/my doc.pdf>"))
    }

    // MARK: - The preview does not keep what it decrypted

    @Test func lockingTheVaultMakesThePreviewLoadAgain() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.show(text: "![[pic.png]]", path: "Other.md")
        let before = host.controller.loadCount
        #expect(session.locks.lock())
        #expect(await eventually { host.controller.loadCount > before })
        let afterLock = host.controller.loadCount
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { host.controller.loadCount > afterLock })
    }

    // MARK: - Attachments are released only with their notes

    @Test func anAttachmentStaysEncryptedWhenItsNoteCouldNotBeUnprotected() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        // The plain name is taken by a newer file: the note stays protected.
        try folder.write("Secret.md", "newer text\n")
        await session.reload()
        _ = try? await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(folder.exists("Secret.md.n62lock"))
        #expect(folder.exists("attachments/pic.png.n62lock") && !folder.exists("attachments/pic.png"))
        #expect(folder.exists("attachments/chart.png.n62lock") && !folder.exists("attachments/chart.png"))
        #expect(filesContaining(marker + "a", below: folder.url).isEmpty)
    }

    // MARK: - A lock with copies that was interrupted is completed whole

    @Test func aLockInterruptedBeforeTheCopiesWereMadeMakesThemAndRedirectsTheLinks() async throws {
        let folder = try folder(shared: true)
        let session = try await start(folder)
        defer { session.stop() }
        let record = try LockJournalRecord.transition(
            .lock,
            items: [
                .init(
                    from: "attachments/chart.png", to: "attachments/chart-2.png.n62lock", mode: .copy,
                    isAttachment: true),
                .init(from: "Secret.md", to: "Secret.md.n62lock"),
            ], device: "mac-test")
        try session.lockJournal.beginPending(record)

        await session.recoverLockTransitions()
        #expect(session.lockJournal.pending().isEmpty)
        #expect(folder.exists("attachments/chart-2.png.n62lock"))
        #expect(try fileBytes(folder, "attachments/chart.png") == Data(imageBytes("b")), "the original stays")
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let text = try #require(session.openNote).text
        #expect(text.contains("![](attachments/chart-2.png)") && !text.contains("chart.png)"))
    }

    // MARK: - An item that was not finished is withdrawn from the journal

    @Test func anItemThatCouldNotBeFinishedIsCancelledInTheJournal() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // An encrypted file of that name exists already: the attachment stays readable and the other devices must
        // not take the record for a lock of it.
        try folder.writeBytes("attachments/pic.png.n62lock", Array("N62LOCK 1\nforeign".utf8))
        let report = try await session.lockNote("Secret.md")
        #expect(report.issues.contains { $0.path == "attachments/pic.png" && $0.reason == .destinationExists })
        #expect(folder.exists("attachments/pic.png"))

        let journal = session.lockJournal
        let transition = try #require(journal.records().first { $0.kind == .transition })
        let cancel = try #require(journal.records().first { $0.kind == .cancel })
        #expect(cancel.cancels == transition.id)
        #expect(cancel.items.map(\.from) == ["attachments/pic.png"])
        #expect(journal.pending().isEmpty)
    }

    @Test func aTransitionThatCannotBeWrittenWholeLeavesNoRecordAndNoMark() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        // The second chunk (more than 1000 items) cannot be written: a path that leaves the vault.
        var items = (0..<1000).map { LockJournalRecord.Item(from: "n\($0).md", to: "n\($0).md.n62lock") }
        items.append(.init(from: "../outside.md", to: "../outside.md.n62lock"))
        let journal = session.lockJournal
        #expect(throws: (any Error).self) {
            try VaultSession.beginTransitions(journal, .lock, items, vault: session.vault, device: "mac-test")
        }
        #expect(journal.records().isEmpty)
        #expect(journal.pending().isEmpty)
        // And a recovery has nothing to carry out.
        await session.recoverLockTransitions()
        #expect(journal.records().isEmpty)
    }
}

extension VaultSession {
    /// The public key of the vault after its keys were set up with the password `pw`.
    static func makeTestKey(_ folder: TempFolder) throws -> LockPublicKey {
        let created = try LockKeyFile.create(
            password: "pw", withRecovery: false, kdf: KDFParameters(iterations: 1, salt: Data(repeating: 7, count: 16)),
            policy: .testing, random: SystemLockRandom())
        let storage = LockKeyStorage(vaultRoot: folder.url)
        try storage.save(created.file)
        try storage.save(try LockedIndex(primaryKid: created.file.kid))
        return created.unlocked.publicKey
    }
}
