import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Protecting a folder encrypts every file in it (#1393), not only the notes and what they link to.
@MainActor
@Suite(.serialized) struct ProtectedFolderEncryptionTests {
    private static let word = "FOLDER-FILE-MARKER-1393"

    private static let plainFiles = [
        "Private/loose.png", "Private/table.csv", "Private/data.json", "Private/flow.puml",
        "Private/Deep/scan.pdf", "Private/attachments/unused.zip",
    ]

    private func makeFolder(files: [String] = plainFiles) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n\n![[pic.png]]\n")
        try folder.writeBytes("attachments/pic.png", imageBytes(Self.word))
        for file in files { try folder.write(file, "{\"\(Self.word)\": \"\(file.count)\"}\n") }
        try folder.write("Public.md", "# Public\n")
        return folder
    }

    private func start(_ folder: TempFolder, indexed: Bool = false) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices(), indexed: indexed)
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    private func expectEncrypted(_ folder: TempFolder, _ paths: [String]) {
        for path in paths {
            #expect(!folder.exists(path), "readable: \(path)")
            #expect(folder.exists(path + ".n62lock"), "not encrypted: \(path)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func protectingAFolderEncryptsEveryFileInIt() async throws {
        let folder = try makeFolder()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Private")
        #expect(Set(plan.exclusive) == Set(Self.plainFiles + ["attachments/pic.png"]))
        #expect(plan.usedOutside.isEmpty && plan.shared.isEmpty && plan.tooLarge.isEmpty)

        let result = try await session.lockFolder("Private")
        #expect(result.failures.isEmpty && result.attachments.issues.isEmpty)
        expectEncrypted(folder, Self.plainFiles + ["attachments/pic.png"])
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderWithFilesAndNoNotesIsEncryptedToo() async throws {
        let folder = try TempFolder()
        try folder.write("Private/table.csv", "a,\(Self.word)\n")
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        expectEncrypted(folder, ["Private/table.csv"])
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileThatANoteOutsideUsesStaysReadable() async throws {
        let folder = try makeFolder()
        try folder.write("Public.md", "# Public\n\n![](Private/loose.png)\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Private")
        #expect(plan.usedOutside == ["Private/loose.png"])
        #expect(!plan.exclusive.contains("Private/loose.png") && plan.shared.isEmpty)
        _ = try await session.lockFolder("Private")
        #expect(folder.exists("Private/loose.png") && !folder.exists("Private/loose.png.n62lock"))
        expectEncrypted(folder, ["Private/table.csv"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileOverTheLimitStaysReadableAndIsNamed() async throws {
        let folder = try makeFolder(files: ["Private/table.csv"])
        // A sparse file: only its size counts, nothing reads it.
        try folder.write("Private/big.zip", "x")
        let big = try FileHandle(forWritingTo: folder.url.appendingPathComponent("Private/big.zip"))
        try big.truncate(atOffset: UInt64(LockedAttachment.maximumPlainSize + 1))
        try big.close()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Private")
        #expect(plan.tooLarge == ["Private/big.zip"])
        let result = try await session.lockFolder("Private")
        #expect(result.attachments.issues.map(\.path) == ["Private/big.zip"])
        #expect(folder.exists("Private/big.zip"))
        expectEncrypted(folder, ["Private/table.csv"])
    }

    /// The run that stopped after the mark, or a file that arrived later: protecting again finishes the work.
    @Test(.timeLimit(.minutes(1)))
    func protectingAgainEncryptsWhatIsStillReadable() async throws {
        let folder = try makeFolder()
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try folder.write("Private/later.csv", "a,\(Self.word)\n")
        await session.reload()
        try await session.locks.unlock(password: "pw")
        _ = try await session.lockFolder("Private")
        expectEncrypted(folder, Self.plainFiles + ["Private/later.csv"])
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anInterruptedProtectionOfFilesIsFinished() async throws {
        let folder = try makeFolder(files: ["Private/table.csv", "Private/data.json"])
        let session = try await start(folder)
        defer { session.stop() }
        let journal = LockJournalStorage(vaultRoot: folder.url, chunkSize: 1)
        _ = try VaultSession.beginTransitions(
            journal, .lock,
            [
                .init(from: "Private/table.csv", to: "Private/table.csv.n62lock", isAttachment: true),
                .init(from: "Private/data.json", to: "Private/data.json.n62lock", isAttachment: true),
            ], vault: session.vault, device: "mac-test")

        await session.recoverLockTransitions()
        #expect(journal.pending().isEmpty)
        expectEncrypted(folder, ["Private/table.csv", "Private/data.json"])
    }

    @Test(.timeLimit(.minutes(1)))
    func removingTheProtectionGivesEveryFileBack() async throws {
        let folder = try makeFolder()
        let before = try Self.plainFiles.map { try fileBytes(folder, $0) }
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        let result = try await session.unlockFolderPermanently("Private")
        #expect(result.failures.isEmpty && result.attachments.issues.isEmpty)
        #expect(try Self.plainFiles.map { try fileBytes(folder, $0) } == before)
        for path in Self.plainFiles { #expect(!folder.exists(path + ".n62lock")) }
        #expect(folder.exists("attachments/pic.png"))
    }

    /// The text of a data file is in the search index; it goes with the file.
    @Test(.timeLimit(.minutes(1)))
    func theSearchIndexKeepsNothingOfAnEncryptedFile() async throws {
        let folder = try makeFolder(files: ["Private/data.json"])
        let indexFolder = try TempFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), indexed: true, indexFolder: indexFolder.url)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(!filesContaining(Self.word, below: indexFolder.url).isEmpty, "the index holds the text before")
        _ = try await session.lockFolder("Private")
        await session.reload()
        await session.waitForIndex()
        #expect(await eventually { filesContaining(Self.word, below: indexFolder.url).isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aProtectedFolderWithFilesCanStillBeRenamed() async throws {
        let folder = try makeFolder(files: ["Private/table.csv"])
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        await session.waitForIndex()
        let preview = try await session.planRefactor(.rename(path: "Private", name: "Hidden"))
        _ = try await session.applyRefactor(preview)
        #expect(folder.exists("Hidden/table.csv.n62lock") && !folder.exists("Private/table.csv.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func theDialogSaysHowMuchIsEncryptedAndWhatIsNot() async throws {
        let folder = try makeFolder()
        try folder.write("Public.md", "# Public\n\n![](Private/loose.png)\n")
        let session = try await start(folder)
        defer { session.stop() }
        let model = LockFlowModel(session: session, flow: .lock(path: "Private", isFolder: true))
        await model.loadPlan()
        #expect(model.folderScope == FolderScope(notes: 1, files: Self.plainFiles.count))
    }

    /// The offer to unprotect attachments that no note links to must not reach into a protected folder.
    @Test(.timeLimit(.minutes(1)))
    func filesOfAProtectedFolderAreNotOfferedAsOrphans() async throws {
        let folder = try makeFolder(files: ["Private/table.csv"])
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        #expect(await session.orphanedProtectedAttachments().isEmpty)
        let report = try await session.releaseOrphanedAttachments()
        #expect(report.released.isEmpty && folder.exists("Private/table.csv.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func unprotectingANoteLeavesTheFilesOfItsProtectedFolderEncrypted() async throws {
        let folder = try makeFolder(files: ["Private/table.csv"])
        try folder.write("Private/Secret.md", "# Secret\\n\\n[[table.csv]]\\n")
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        _ = try await session.unlockNotePermanently("Private/Secret.md.n62lock")
        #expect(folder.exists("Private/table.csv.n62lock") && !folder.exists("Private/table.csv"))
    }

    /// A vault that cannot be read as a whole: nothing is encrypted, and that is said.
    @Test(.timeLimit(.minutes(1)))
    func aFolderOfFilesThatCannotBeProtectedSaysSo() async throws {
        let folder = try TempFolder()
        try folder.write("Private/table.csv", "a,\\(Self.word)\\n")
        try folder.write("Hidden/note.md", "x\n")
        let session = try await start(folder)
        defer { session.stop() }
        VaultSession.ScanIO.setUnreadable(["Hidden"], in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }
        let result = try await session.lockFolder("Private")
        #expect(folder.exists("Private/table.csv"))
        #expect(result.attachments.issues.map(\.path) == ["Private/table.csv"])
    }
}
