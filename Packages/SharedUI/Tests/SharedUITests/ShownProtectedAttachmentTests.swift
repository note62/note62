import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The protected attachment a sheet shows from memory follows its own path: nothing old stays on the screen.
@MainActor
@Suite struct ShownProtectedAttachmentTests {
    private let picture = "attachments/pic.png.n62lock"
    private let chart = "attachments/chart.png.n62lock"

    private func shown() async throws -> (TempFolder, ShownProtectedAttachment) {
        let fixtures = ProtectedAttachmentsTests()
        let folder = try fixtures.folder()
        let session = try await fixtures.start(folder)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let shown = ShownProtectedAttachment(session: session, path: picture)
        await shown.load()
        #expect(shown.content == .data(Data(imageBytes("a"))))
        return (folder, shown)
    }

    @Test func aReplacedFileIsReadAgain() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        let before = shown.generation
        try folder.writeBytes(picture, Array(Data(contentsOf: folder.url.appendingPathComponent(chart))))
        await session.handle([.changed(picture)])
        #expect(shown.generation != before)
        await shown.load()
        #expect(shown.content == .data(Data(imageBytes("b"))))
    }

    @Test func aDeletedFileDropsItsContent() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(picture))
        await session.handle([.changed(picture)])
        #expect(shown.isGone)
        #expect(shown.content == nil)
        await shown.load()
        #expect(shown.content == nil)
    }

    @Test func aMovedFileDropsItsContent() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        let moved = "attachments/moved.png.n62lock"
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent(picture), to: folder.url.appendingPathComponent(moved))
        await session.handle([.changed(picture), .changed(moved)])
        #expect(shown.isGone)
        #expect(shown.content == nil)
    }

    @Test func aReloadWithoutAnEventAlsoNoticesTheDeletion() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(picture))
        await session.reload()
        #expect(shown.isGone)
        #expect(shown.content == nil)
    }

    @Test func aLockDropsTheContent() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        // The folder stays until the end: nothing below uses it.
        defer { withExtendedLifetime(folder) { session.stop() } }
        session.locks.lock()
        await shown.load()
        #expect(shown.content == .locked)
    }

    @Test func anotherFileChangesNothing() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        let before = shown.generation
        try folder.write("Other.md", "# Other\n\nchanged\n")
        await session.handle([.changed("Other.md")])
        #expect(shown.generation == before)
        #expect(!shown.isGone)
    }

    @Test func aStoppedViewIsNotToldAnyMore() async throws {
        let (folder, shown) = try await shown()
        let session = shown.session
        defer { session.stop() }
        shown.stop()
        #expect(shown.content == nil)
        let before = shown.generation
        try folder.writeBytes(picture, Array("N62LOCK 1\nnew".utf8))
        await session.handle([.changed(picture)])
        #expect(shown.generation == before)
    }
}
