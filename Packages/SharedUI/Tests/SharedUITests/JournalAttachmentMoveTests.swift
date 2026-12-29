import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Protecting a journal moves the attachments that only its entries use into its folder (ADR 0015).
@MainActor
@Suite struct JournalAttachmentMoveTests {
    private static let entry = "Trip/2026-12-29.md"
    private static let source = "Pictures/pic.png"
    private static let moved = "Trip/attachments/pic.png.n62lock"

    private func vault(
        _ files: [String: String], pictures: [String] = [source]
    ) async throws -> (folder: TempFolder, session: VaultSession) {
        let folder = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        for path in pictures { try folder.writeBytes(path, imageBytes(path)) }
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Trip"), forbidding: [])
        return (folder, session)
    }

    /// The text of a locked note, read from its file.
    private func text(_ path: String, in folder: TempFolder, _ session: VaultSession) throws -> String {
        let unlocked = try #require(session.locks.currentSession)
        return try #require(NoteText.decode(try unlocked.decrypt(fileBytes(folder, path + ".n62lock"))))
    }

    @Test func aPictureThatOnlyAnEntryUsesClosesWithTheJournal() async throws {
        let (folder, session) = try await vault([
            Self.entry: "![](../Pictures/pic.png) ![[pic.png]] ![[Pictures/pic.png|200]]\n"
        ])
        defer { session.stop() }
        let result = try await session.lockFolder("Trip")
        #expect(result.attachments.issues.isEmpty && result.attachments.protected == [Self.moved])
        try await session.locks.unlock(password: "pw")
        await session.reload()
        #expect(folder.exists(Self.moved))
        #expect(!folder.exists(Self.source) && !folder.exists(Self.source + ".n62lock"))
        #expect(await session.protectedAttachmentContent(at: Self.moved) == .locked)
        session.openJournal(containing: "Trip")
        #expect(
            await session.protectedAttachmentContent(at: Self.moved) == .data(Data(imageBytes(Self.source))))
        #expect(
            try text(Self.entry, in: folder, session).contains(
                "![](attachments/pic.png) ![[pic.png]] ![[Trip/attachments/pic.png|200]]"))
        #expect(session.lockJournal.pending().isEmpty)
    }

    @Test func aPictureThatANoteOutsideUsesStaysAndTheJournalGetsItsOwnCopy() async throws {
        let (folder, session) = try await vault([
            Self.entry: "![](../Pictures/pic.png)\n", "Public.md": "![](Pictures/pic.png)\n",
        ])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        #expect(folder.exists(Self.source))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Public.md"), encoding: .utf8)
                .contains("![](Pictures/pic.png)"))
        #expect(folder.exists("Trip/attachments/pic-2.png.n62lock"))
        #expect(try text(Self.entry, in: folder, session).contains("![](attachments/pic-2.png)"))
    }

    /// A locked note outside that cannot be read now may use the picture: it is encrypted where it is, as before.
    @Test(arguments: [true, false])
    func aPictureThatALockedNoteMayUseStaysWhereItIs(isUnlocked: Bool) async throws {
        let (folder, session) = try await vault([
            Self.entry: "![](../Pictures/pic.png)\n", "Secret.md": "nothing yet\n",
        ])
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        if isUnlocked {
            try LockedFile.encrypt(Data("![](Pictures/pic.png)\n".utf8), to: try session.locks.publicKey())
                .write(to: folder.url.appendingPathComponent("Secret.md.n62lock"))
            try await session.locks.unlock(password: "pw")
        }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        #expect(folder.exists(Self.source + ".n62lock") && !folder.exists(Self.source) && !folder.exists(Self.moved))
        #expect(try text(Self.entry, in: folder, session).contains("![](../Pictures/pic.png)"))
    }

    /// The name is taken by another file of the vault, also one that the bare name of a link could mean.
    @Test func aPictureWithATakenNameGetsAFreeOne() async throws {
        let (folder, session) = try await vault(
            ["Trip/2025/2025-06-01.md": "[p]: ../../Pictures/pic.png \"x\"\n\n![][p] ![[Pictures/pic.png]]\n"],
            pictures: [Self.source, "Trip/attachments/pic.png"])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        #expect(folder.exists(Self.moved) && folder.exists("Trip/attachments/pic-2.png.n62lock"))
        #expect(!folder.exists(Self.source) && !folder.exists(Self.source + ".n62lock"))
        let text = try text("Trip/2025/2025-06-01.md", in: folder, session)
        #expect(text.contains("[p]: ../attachments/pic-2.png \"x\""))
        #expect(text.contains("![[Trip/attachments/pic-2.png]]"))
    }

    /// An include is not a link that can be changed: the file stays where the diagram looks for it.
    @Test func aFileThatADiagramIncludesStaysWhereItIs() async throws {
        let (folder, session) = try await vault(
            [
                Self.entry: "```plantuml\n@startuml\n!include ../Pictures/common.puml\n@enduml\n```\n",
                "Pictures/common.puml": "title x\n",
            ], pictures: [])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        #expect(folder.exists("Pictures/common.puml.n62lock") && !folder.exists("Trip/attachments"))
    }

    /// A diagram file finds its includes from its own folder, also the encrypted copy of a shared one.
    @Test(arguments: [false, true])
    func aDiagramFileThatIncludesAnotherStaysInItsFolder(isShared: Bool) async throws {
        var files = [
            Self.entry: "![[flow.puml]]\n", "Pictures/common.puml": "title x\n",
            "Pictures/flow.puml": "@startuml\n!include common.puml\n@enduml\n",
        ]
        if isShared { files["Public.md"] = "![[flow.puml]]\n" }
        let (folder, session) = try await vault(files, pictures: [])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        #expect(!folder.exists("Trip/attachments") && folder.exists("Pictures/flow.puml") == isShared)
        #expect(folder.exists(isShared ? "Pictures/flow-2.puml.n62lock" : "Pictures/flow.puml.n62lock"))
    }

    /// `![[pic.png]]` is the note `pic.png.md` when there is one: a link with a path keeps a path, and a new name is not
    /// that of a note.
    @Test func aLinkDoesNotTurnIntoOneToANote() async throws {
        let (folder, session) = try await vault(
            [
                Self.entry: "![[Pictures/pic.png]] ![[Pictures/b.png]] ![[b.png]]\n", "pic.png.md": "a note\n",
                "b-2.png.md": "a note\n",
            ], pictures: [Self.source, "Pictures/b.png", "Other/x/b.png"])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        let text = try text(Self.entry, in: folder, session)
        #expect(text.contains("![[Trip/attachments/pic.png]] ![[Trip/attachments/b-3.png]] ![[b-3.png]]"))
        #expect(folder.exists(Self.moved) && folder.exists("Trip/attachments/b-3.png.n62lock"))
    }

    /// The same for a note that lies where the picture would go: the picture stays, the link still shows it.
    @Test(arguments: ["pic.png.md", "PIC.png.md"])
    func aNoteAtTheNewPlaceLeavesThePictureInPlace(name: String) async throws {
        let (folder, session) = try await vault([
            Self.entry: "![[Pictures/pic.png]]\n", "Trip/attachments/" + name: "a note\n",
        ])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        #expect(folder.exists(Self.source + ".n62lock") && !folder.exists(Self.source) && !folder.exists(Self.moved))
        #expect(try text(Self.entry, in: folder, session).contains("![[Pictures/pic.png]]"))
    }

    /// A wikilink cannot hold the path of this journal: the picture stays where the link finds it.
    @Test func aLinkThatCannotHoldThePathLeavesThePictureInPlace() async throws {
        let folder = try TempFolder()
        try folder.write("Trip #1/2026-12-29.md", "![[Pictures/pic.png]]\n")
        try folder.writeBytes(Self.source, imageBytes(Self.source))
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Trip #1"), forbidding: [])
        _ = try await session.lockFolder("Trip #1")
        #expect(folder.exists(Self.source + ".n62lock") && !folder.exists("Trip #1/attachments"))
    }

    @Test func aFolderThatIsNoJournalMovesNothing() async throws {
        let (folder, session) = try await vault(["Private/A.md": "![](../Pictures/pic.png)\n"])
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        #expect(folder.exists(Self.source + ".n62lock") && !folder.exists("Private/attachments"))
    }

    @Test func theDialogTellsHowManyFilesMove() async throws {
        let (folder, session) = try await vault([Self.entry: "![](../Pictures/pic.png)\n"])
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Trip")
        #expect(plan.moving == [Self.source] && folder.exists(Self.source))
    }

    @Test func turningTheProtectionOffMovesNothingBack() async throws {
        let (folder, session) = try await vault([Self.entry: "![](../Pictures/pic.png)\n"])
        defer { session.stop() }
        _ = try await session.lockFolder("Trip")
        try await session.locks.unlock(password: "pw")
        session.openJournal(containing: "Trip")
        _ = try await session.unlockFolderPermanently("Trip")
        #expect(folder.exists("Trip/attachments/pic.png") && !folder.exists(Self.source))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent(Self.entry), encoding: .utf8)
                .contains("![](attachments/pic.png)"))
    }

    /// Where the app ended.
    enum Stage: CaseIterable {
        case planned, copied, redirected, encrypted
    }

    /// The app ended in the middle: at every step the entry has a picture, and the next start finishes the move with
    /// nothing readable left, whether the notes are unlocked or not.
    @Test(arguments: Stage.allCases, [true, false])
    func anInterruptedMoveIsFinished(stage: Stage, isUnlocked: Bool) async throws {
        let (folder, session) = try await vault([Self.entry: "![](../Pictures/pic.png)\n"])
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Trip")
        var job = VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: [Self.entry], plan: plan, choice: .copy, copyNames: [:],
            key: try session.locks.publicKey(), session: nil, device: "mac-test")
        job.moved = VaultSession.moveStamps(job)
        let journal = session.lockJournal
        let records = try VaultSession.beginTransitions(
            journal, .lock, VaultSession.lockItems(job), vault: session.vault, device: "mac-test",
            covered: plan.links, included: plan.included, moved: job.moved)
        PublishWitness.$record.withValue(VaultSession.publishWitness(journal, records)) {
            guard stage != .planned else { return }
            _ = AttachmentProtection.encryptFreshCopy(
                vault: session.vault, path: Self.source, copyName: "Trip/attachments/pic.png", key: job.key,
                session: nil)
            guard stage != .copied else { return }
            #expect(
                AttachmentProtection.redirectLinks(
                    vault: session.vault, tree: session.root, note: Self.entry,
                    renames: [Self.source: "Trip/attachments/pic.png"], whileLocking: true))
            guard stage != .redirected else { return }
            _ = AttachmentProtection.encryptInPlace(
                vault: session.vault, path: Self.source, key: job.key, session: nil)
        }
        if !isUnlocked { session.locks.lock() }
        await session.recoverLockTransitions()
        #expect(filesContaining(marker + Self.source, below: folder.url).isEmpty)
        // Whether the copy holds what the encrypted original holds is only known with the key.
        #expect(journal.pending().isEmpty == (isUnlocked || stage != .encrypted))
        try await session.locks.unlock(password: "pw")
        await session.recoverLockTransitions()
        #expect(journal.pending().isEmpty)
        #expect(folder.exists(Self.moved) && folder.exists(Self.entry + ".n62lock") && !folder.exists(Self.entry))
        #expect(!folder.exists(Self.source) && !folder.exists(Self.source + ".n62lock"))
        #expect(try text(Self.entry, in: folder, session).contains("![](attachments/pic.png)"))
        let unlocked = try #require(session.locks.currentSession)
        #expect(try unlocked.decrypt(fileBytes(folder, Self.moved)) == Data(imageBytes(Self.source)))
    }

    /// The picture was replaced after the app ended: the newer content is what the journal keeps.
    @Test func aPictureChangedAfterTheInterruptionIsNotLost() async throws {
        let (folder, session) = try await vault([Self.entry: "![](../Pictures/pic.png)\n"])
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLockingFolder: "Trip")
        var job = VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: [Self.entry], plan: plan, choice: .copy, copyNames: [:],
            key: try session.locks.publicKey(), session: nil, device: "mac-test")
        job.moved = VaultSession.moveStamps(job)
        let records = try VaultSession.beginTransitions(
            session.lockJournal, .lock, VaultSession.lockItems(job), vault: session.vault, device: "mac-test",
            covered: plan.links, included: plan.included, moved: job.moved)
        PublishWitness.$record.withValue(VaultSession.publishWitness(session.lockJournal, records)) {
            _ = AttachmentProtection.encryptFreshCopy(
                vault: session.vault, path: Self.source, copyName: "Trip/attachments/pic.png", key: job.key,
                session: nil)
        }
        try folder.writeBytes(Self.source, imageBytes("a newer picture"))
        session.locks.lock()
        await session.recoverLockTransitions()
        try await session.locks.unlock(password: "pw")
        let unlocked = try #require(session.locks.currentSession)
        #expect(try unlocked.decrypt(fileBytes(folder, Self.moved)) == Data(imageBytes("a newer picture")))
        #expect(!folder.exists(Self.source) && !folder.exists(Self.source + ".n62lock"))
    }
}
