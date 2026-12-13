import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Archive: a move into the folder with the role Archive (docs/09).
@MainActor
@Suite struct ArchiveTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nSee [C](Work/C.md).\n")
        try folder.write("B.md", "# B\n")
        try folder.write("Work/C.md", "# C\n")
        try folder.write("Work/Deep/D.md", "# D\n")
        try folder.write("Archive/Old.md", "# Old\n")
        try folder.write("Archive/Sub/Older.md", "# Older\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        try folder.write("Work/picture.png", "png")
        return folder
    }

    private func session(_ folder: TempFolder, role: Bool = true) async throws -> VaultSession {
        if role { try Vault.open(at: folder.url).setFolderRole(.archive, to: "Archive") }
        return try await makeIndexedSession(folder)
    }

    private func run(_ model: RefactorModel) async {
        await model.submit()
        if case .preview = model.phase { await model.confirm() }
    }

    @Test func aNoteGoesIntoTheArchiveAndTheLinksToItFollow() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Work/C.md") == .available(folder: "Archive"))
        let model = try #require(session.archiveModel(for: "Work/C.md"))
        await run(model)
        guard case .done(let outcome) = model.phase else {
            Issue.record("not done: \(model.phase)")
            return
        }
        #expect(outcome.destination == "Archive/C.md")
        #expect(folder.exists("Archive/C.md"))
        #expect(!folder.exists("Work/C.md"))
        let linking = try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(linking.contains("Archive/C.md"))
        #expect(session.latestUndo == .refactor)
    }

    @Test func theArchiveCanBeTakenBackLikeAMove() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.archiveModel(for: "B.md"))
        await run(model)
        #expect(folder.exists("Archive/B.md"))
        try await session.undoLastRefactor()
        #expect(folder.exists("B.md"))
        #expect(!folder.exists("Archive/B.md"))
        #expect(session.latestUndo == nil)
    }

    @Test func aFolderGoesIntoTheRootOfTheArchiveWithItsNotes() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.archiveModel(for: "Work/Deep"))
        await run(model)
        #expect(folder.exists("Archive/Deep/D.md"))
        #expect(!folder.exists("Work/Deep"))
    }

    @Test func withoutAFolderForTheRoleTheActionExplainsInsteadOfMoving() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, role: false)
        defer { session.stop() }
        #expect(session.archiveFolder == nil)
        #expect(session.archiveOffer(for: "B.md") == .unavailable(.noFolder))
        #expect(session.archiveOffer(for: "Work") == .unavailable(.noFolder))
        #expect(session.archiveModel(for: "B.md") == nil)
    }

    @Test func aRoleWhoseFolderIsGoneHasNoFolder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Archive"))
        await session.reload()
        #expect(session.archiveOffer(for: "B.md") == .unavailable(.noFolder))
    }

    @Test func whatIsInTheArchiveAlreadyIsNotOffered() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Archive") == .hidden)
        #expect(session.archiveOffer(for: "Archive/Old.md") == .hidden)
        #expect(session.archiveOffer(for: "Archive/Sub") == .hidden)
        #expect(session.archiveOffer(for: "Archive/Sub/Older.md") == .hidden)
        #expect(session.archiveOffer(for: "") == .hidden)
        #expect(session.archiveOffer(for: "Nope.md") == .hidden)
        #expect(session.archiveOffer(for: "Work/picture.png") == .hidden)
    }

    @Test func aFolderThatHoldsTheArchiveIsNotOffered() async throws {
        let folder = try vaultFolder()
        try folder.write("Projects/Done/Old.md", "# Old\n")
        try Vault.open(at: folder.url).setFolderRole(.archive, to: "Projects/Done")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Projects") == .hidden)
        #expect(session.archiveOffer(for: "Projects/Done") == .hidden)
        #expect(session.archiveOffer(for: "B.md") == .available(folder: "Projects/Done"))
    }

    @Test func aNameTakenInTheArchiveIsReportedLikeInAMove() async throws {
        let folder = try vaultFolder()
        try folder.write("Archive/B.md", "# Another B\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.archiveModel(for: "B.md"))
        await run(model)
        guard case .failed = model.phase else {
            Issue.record("not failed: \(model.phase)")
            return
        }
        #expect(folder.exists("B.md"))
        #expect(session.lastRefactor == nil)
    }

    @Test func aLockedNoteIsNotArchived() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Secret.md.n62lock") == .unavailable(.locked))
        #expect(session.archiveModel(for: "Secret.md.n62lock") == nil)
        #expect(folder.exists("Secret.md.n62lock"))
    }

    @Test func aNoteThatIsBeingLockedOrTrashedIsRefusedInEveryWindow() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.pathsBeingLocked.insert("B.md")
        #expect(second.archiveOffer(for: "B.md") == .unavailable(.busy(.beingLocked)))
        first.pathsBeingLocked.removeAll()
        second.items.beingTrashed.insert("B.md")
        first.items.beingTrashed.insert("B.md")
        #expect(first.archiveOffer(for: "B.md") == .unavailable(.busy(.beingMoved)))
        // A request that was made before is refused when its plan is made.
        let model = try #require(first.moveModel(for: "B.md", into: "Archive"))
        await model.submit()
        #expect(model.phase == .failed(.beingTrashed))
        #expect(folder.exists("B.md"))
    }

    @Test func aFolderWithARoleOrHoldingOneIsNotArchived() async throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        try vault.setFolderRole(.projects, to: "Work/Deep")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Work/Deep") == .unavailable(.hasRole))
        #expect(session.archiveOffer(for: "Work") == .unavailable(.hasRole))
        #expect(session.archiveModel(for: "Work") == nil)
        #expect(ArchiveBlock.hasRole.message != nil)
        // A note in such a folder is not a folder with a role.
        #expect(session.archiveOffer(for: "Work/C.md") == .available(folder: "Archive"))
        #expect(folder.exists("Work/Deep/D.md"))
    }

    @Test func aLockedNoteIsExplainedAsLockedEvenWithoutAnArchiveFolder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, role: false)
        defer { session.stop() }
        #expect(session.archiveOffer(for: "Secret.md.n62lock") == .unavailable(.locked))
    }

    @Test func aFolderThatIsOnItsWayToTheTrashIsNotATarget() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        second.items.beingTrashed.insert("Archive")
        first.items.beingTrashed.insert("Archive")
        #expect(first.archiveOffer(for: "B.md") == .unavailable(.busy(.beingMoved)))
        #expect(first.archiveModel(for: "B.md") == nil)
    }

    @Test func anArchiveModelHasNoWayBackToAChooser() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.archiveModel(for: "B.md"))
        #expect(model.isArchive && !model.hasInputStep && model.autoSubmit)
        await model.startIfAutomatic()
        guard case .preview = model.phase else {
            Issue.record("no preview: \(model.phase)")
            return
        }
        model.back()
        #expect(model.phase != .input)
        let plain = try #require(session.moveModel(for: "B.md", into: "Archive"))
        #expect(!plain.isArchive && plain.hasInputStep)
    }

    @Test func aLockStartedAfterThePreviewStopsTheConfirmationInAnotherWindow() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        let model = try #require(first.archiveModel(for: "B.md"))
        await model.submit()
        guard case .preview = model.phase else {
            Issue.record("no preview: \(model.phase)")
            return
        }
        second.pathsBeingLocked.insert("B.md")
        await model.confirm()
        #expect(model.phase == .failed(.noteBeingLocked))
        #expect(folder.exists("B.md"))
        #expect(!folder.exists("Archive/B.md"))
        // The same for the trash, and for the folder it would go to.
        second.pathsBeingLocked.removeAll()
        let again = try #require(first.archiveModel(for: "B.md"))
        await again.submit()
        second.items.beingTrashed.insert("Archive")
        await again.confirm()
        #expect(again.phase == .failed(.beingTrashed))
        #expect(folder.exists("B.md"))
    }

    @Test func whatLiesInAFolderOnItsWayToTheTrashIsRefusedButANeighbourIsNot() async throws {
        let folder = try vaultFolder()
        try folder.write("Workshop/F.md", "# F\n")
        let first = try await session(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        second.items.beingTrashed.insert("Work")
        first.items.beingTrashed.insert("Work")
        #expect(first.archiveOffer(for: "Work/C.md") == .unavailable(.busy(.beingMoved)))
        #expect(first.archiveOffer(for: "Work/Deep") == .unavailable(.busy(.beingMoved)))
        #expect(first.archiveOffer(for: "Workshop/F.md") == .available(folder: "Archive"))
        // A preview made before is refused at the confirmation, for a note below the folder as well.
        first.items.beingTrashed.removeAll()
        second.items.beingTrashed.removeAll()
        let model = try #require(first.archiveModel(for: "Work/C.md"))
        await model.submit()
        first.items.beingTrashed.insert("Work")
        second.items.beingTrashed.insert("Work")
        await model.confirm()
        #expect(model.phase == .failed(.beingTrashed))
        #expect(folder.exists("Work/C.md"))
    }

    @Test func theOpenTabFollowsTheArchivedNote() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        let model = try #require(session.archiveModel(for: "B.md"))
        await run(model)
        #expect(session.activeTab?.path == "Archive/B.md")
    }
}
