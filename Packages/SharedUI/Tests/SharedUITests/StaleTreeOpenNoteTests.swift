import Foundation
import Testing
import VaultKit
import os

@testable import SharedUI

/// A batch of changes reads the disk off the main actor and its tree is taken in later. On a slow machine a note can
/// come back and be opened in between (a folder replaced by a file and then by the folder again): the tree that is
/// taken in was read before the note came back, so it does not have it. The note is still on disk and stays open
/// (issue 1105). The order is forced: the batch is held after it read the disk until the note is open.
@MainActor
@Suite struct StaleTreeOpenNoteTests {
    /// Holds the first batch of changes after it has read the disk, until the test lets it go.
    private final class Pause: Sendable {
        private let reached = OSAllocatedUnfairLock(initialState: false)
        private let release = DispatchSemaphore(value: 0)

        var isReached: Bool { reached.withLock { $0 } }

        func hold() {
            let first = reached.withLock { reached in
                defer { reached = true }
                return !reached
            }
            if first { release.wait() }
        }

        func letGo() { release.signal() }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNoteOpenedWhileABatchReadTheDiskStaysOpenWhenItsFileIsThere() async throws {
        let folder = try TempFolder()
        try folder.write("Public.md", "# Public\n")
        try folder.write("Private/One.md", "# One\n")
        try folder.write("Private/Deep/Two.md", "# Two\n")
        // No watcher of its own: every batch comes from the test.
        let session = try await scenarioSession(folder, pollInterval: 3600)
        defer { session.stop() }
        let pause = Pause()
        VaultSession.ScanIO.setAfterRefresh({ pause.hold() }, in: session.vault)
        defer { VaultSession.ScanIO.setAfterRefresh(nil, in: session.vault) }

        // The folder is replaced by a file; the batch that reports it reads the disk and is held.
        try folder.remove("Private")
        try folder.write("Private", "in the way")
        let late = Task { await session.handle([.subtreeChanged("Private"), .changed("Private")]) }
        #expect(await eventually { pause.isReached })

        // Meanwhile the folder is back and its note is opened from the tree the session still has.
        try folder.remove("Private")
        try folder.write("Private/One.md", "# One\n")
        try folder.write("Private/Deep/Two.md", "# Two\n")
        session.select("Private/Deep/Two.md")
        #expect(await eventually { session.openNote?.path == "Private/Deep/Two.md" })

        // The held batch takes in its tree without the note.
        pause.letGo()
        await late.value
        #expect(session.openNote?.path == "Private/Deep/Two.md")
        #expect(session.note.path == "Private/Deep/Two.md")
        #expect(session.selection == "Private/Deep/Two.md")

        // The next batch reports the folder that came back, and the tree has the note again.
        await session.handle([.subtreeChanged("Private"), .changed("Private")])
        #expect(session.root.item(at: "Private/Deep/Two.md")?.kind == .note)
        #expect(session.openNote?.path == "Private/Deep/Two.md")
    }

    /// A note whose file is really gone is still closed as before.
    @Test(.timeLimit(.minutes(1)))
    func aNoteWhoseFileIsGoneIsClosed() async throws {
        let folder = try TempFolder()
        try folder.write("Public.md", "# Public\n")
        try folder.write("Private/Deep/Two.md", "# Two\n")
        let session = try await scenarioSession(folder, pollInterval: 3600)
        defer { session.stop() }
        session.select("Private/Deep/Two.md")
        #expect(await eventually { session.openNote?.path == "Private/Deep/Two.md" })

        try folder.remove("Private")
        await session.handle([.subtreeChanged("Private")])
        #expect(session.openNote == nil)
        #expect(session.root.item(at: "Private/Deep/Two.md") == nil)
    }
}
