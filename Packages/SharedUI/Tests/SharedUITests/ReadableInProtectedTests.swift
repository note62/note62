import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A file that came from elsewhere and is readable in a protected folder is told apart and can be protected (#1393).
@MainActor
@Suite(.serialized) struct ReadableInProtectedTests {
    private static let word = "ARRIVED-MARKER-1393"

    /// A protected folder, then files written into it from outside the app.
    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n")
        try folder.write("Public.md", "# Public\n\n![](Private/used.csv)\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try folder.write("Private/came.csv", "a,\(Self.word)\n")
        try folder.write("Private/Deep/note.md", "# \(Self.word)\n")
        try folder.write("Private/used.csv", "b,2\n")
        await session.handle([.subtreeChanged("Private")])
        await session.waitForIndex()
        return (folder, session)
    }

    @Test(.timeLimit(.minutes(1)))
    func readableFilesOfAProtectedFolderAreTold() async throws {
        let (_, session) = try await start()
        defer { session.stop() }
        #expect(session.readableInProtected("Private/came.csv") == ["Private/came.csv"])
        #expect(
            Set(session.readableInProtected("Private"))
                == ["Private/came.csv", "Private/Deep/note.md", "Private/used.csv"])
        #expect(session.readableInProtected("Private/Secret.md.n62lock").isEmpty)
        #expect(session.readableInProtected("Public.md").isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReadableFileIsProtectedFromItsStrip() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        #expect(await session.protectReadable("Private/came.csv") == nil)
        #expect(!folder.exists("Private/came.csv") && folder.exists("Private/came.csv.n62lock"))
        #expect(folder.exists("Private/Deep/note.md"), "only the file asked for")
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderIsProtectedAndTheFilesThatStayReadableAreNamed() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let message = await session.protectReadable("Private")
        #expect(message?.contains("used.csv") == true)
        #expect(!folder.exists("Private/came.csv") && !folder.exists("Private/Deep/note.md"))
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
        #expect(folder.exists("Private/used.csv"), "a note outside the folder uses it")
        #expect(session.readableInProtected("Private") == ["Private/used.csv"])
    }
}
