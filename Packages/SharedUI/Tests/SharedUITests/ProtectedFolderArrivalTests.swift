import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A file that is added to a protected folder, or moved into it, is encrypted at once (#1393).
@MainActor
@Suite(.serialized) struct ProtectedFolderArrivalTests {
    private static let word = "ARRIVAL-MARKER-1393"

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n")
        try folder.write("Inbox/table.csv", "a,\(Self.word)\n")
        try folder.write("Inbox/Stuff/data.json", "{\"\(Self.word)\": 1}\n")
        try folder.write("Public.md", "# Public\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        await session.waitForIndex()
        return (folder, session)
    }

    private func move(_ session: VaultSession, _ path: String, into target: String) async throws {
        let preview = try await session.planRefactor(.move(path: path, folder: target))
        _ = try await session.applyRefactor(preview)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileMovedIntoAProtectedFolderIsEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try await move(session, "Inbox/table.csv", into: "Private")
        #expect(!folder.exists("Private/table.csv") && folder.exists("Private/table.csv.n62lock"))
        #expect(session.unprotectedMovedNotes.isEmpty)
        #expect(filesContaining(Self.word, below: folder.url.appendingPathComponent("Private")).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theFilesOfAFolderMovedIntoAProtectedFolderAreEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try await move(session, "Inbox", into: "Private")
        #expect(folder.exists("Private/Inbox/table.csv.n62lock"))
        #expect(folder.exists("Private/Inbox/Stuff/data.json.n62lock"))
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMovedFileThatANoteOutsideUsesStaysReadableAndIsNamed() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try folder.write("Public.md", "# Public\n\n[[table.csv]]\n")
        await session.reload()
        await session.waitForIndex()
        try await move(session, "Inbox/table.csv", into: "Private")
        #expect(folder.exists("Private/table.csv") && !folder.exists("Private/table.csv.n62lock"))
        #expect(session.unprotectedMovedNotes == ["Private/table.csv"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileRestoredIntoAProtectedFolderIsEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try folder.write("Private/late.csv", "a,\(Self.word)\n")
        await session.reload()
        _ = try await session.moveToTrash("Private/late.csv")
        #expect(!folder.exists("Private/late.csv"))
        try await session.restoreLastTrashed()
        #expect(!folder.exists("Private/late.csv") && folder.exists("Private/late.csv.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewDiagramInAProtectedFolderIsBornEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try #require(await session.createDiagram(.mermaid, named: "Flow", in: "Private"))
        #expect(path == "Private/Flow.mermaid.n62lock")
        #expect(!folder.exists("Private/Flow.mermaid"))
        #expect(try fileBytes(folder, path).starts(with: Data("N62LOCK 1".utf8)))
        // The same name again: the next number.
        let second = try #require(await session.createDiagram(.mermaid, named: "Flow", in: "Private"))
        #expect(second == "Private/Flow 2.mermaid.n62lock")
    }
}
