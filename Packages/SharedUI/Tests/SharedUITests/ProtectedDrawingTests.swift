import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Drawings of an open protected note and their unfinished copies (#1393).
@MainActor
@Suite struct ProtectedDrawingTests {
    private static let locked = "Secret.md.n62lock"
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// A drawing whose strokes a search of the disk would find.
    private static func drawn(_ extra: String = "") -> Data {
        DrawingFile.embedding(Data((marker + extra).utf8), in: png)!
    }

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        session.open(Self.locked)
        #expect(await eventually { session.openNote?.path == Self.locked })
        return (folder, session)
    }

    /// The plain path of the one drawing of the note, after it was added.
    private func addDrawing(_ folder: TempFolder, _ session: VaultSession) async throws -> String {
        #expect(await session.insertDrawing(Self.drawn(), into: Self.locked, name: "Drawing"))
        let names = try FileManager.default.contentsOfDirectory(
            atPath: folder.url.appendingPathComponent("attachments").path)
        let name = try #require(names.first)
        #expect(names.count == 1 && name.hasSuffix(".sketch.png.n62lock"))
        return "attachments/" + String(name.dropLast(".n62lock".count))
    }

    @Test func aNewDrawingIsEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        _ = try await addDrawing(folder, session)
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    @Test func aProtectedDrawingOpensFromMemoryOnlyWhenUnlocked() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await addDrawing(folder, session)

        let drawing = try #require(await session.drawingToEdit(at: path))
        #expect(drawing.path == path + ".n62lock")
        #expect(drawing.drawing == Data(marker.utf8))

        session.lockNotes()
        #expect(await eventually { session.openNote == nil })
        #expect(await session.drawingToEdit(at: path) == nil)
    }

    /// The notes were locked while the canvas was open: the public key is enough to write the new version.
    @Test func theNewVersionIsEncryptedOverTheFileAlsoAfterALock() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await addDrawing(folder, session)
        let drawing = try #require(await session.drawingToEdit(at: path))
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        #expect(await session.saveDrawing(Self.drawn("-new"), over: drawing, title: "Drawing") == .overwritten)

        #expect(filesContaining(marker, below: folder.url).isEmpty)
        try await session.locks.unlock(password: "pw")
        let content = await session.protectedAttachmentContent(at: drawing.path)
        #expect(content == .data(Self.drawn("-new")))
    }

    @Test func aDrawingThatChangedMeanwhileGetsAnEncryptedSecondVersion() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await addDrawing(folder, session)
        let drawing = try #require(await session.drawingToEdit(at: path))
        try folder.writeBytes(path + ".n62lock", Array("changed elsewhere".utf8))

        let saved = await session.saveDrawing(Self.drawn("-mine"), over: drawing, title: "Drawing")

        let second = String(path.dropLast(".sketch.png".count)) + "-2.sketch.png"
        #expect(saved == .savedAsNew(second, link: .note))
        #expect(folder.exists(second + ".n62lock") && !folder.exists(second))
        #expect(session.openNote?.editor.text.contains("-2.sketch.png]]") == true)
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    @Test func anUnfinishedDrawingIsKeptEncryptedAndStays() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let container = try TempFolder()
        let drafts = DrawingDrafts(applicationSupport: container.url, vaultID: session.vault.id)
        let open = OpenDrawing(session: session, drafts: drafts, target: Self.locked) { Self.drawn() }

        // The app goes to the background after the notes were locked.
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })
        open.keep()
        open.close()

        let kept = filesContaining("N62LOCK", below: container.url)
        #expect(kept.count == 1)
        #expect(filesContaining(marker, below: container.url).isEmpty)
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        // Until the owner decides what to offer, the next start leaves it where it is.
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)
        #expect(filesContaining("N62LOCK", below: container.url) == kept)
    }

    @Test func aFinishedDrawingLeavesNoCopy() async throws {
        let (_, session) = try await start()
        defer { session.stop() }
        let container = try TempFolder()
        let drafts = DrawingDrafts(applicationSupport: container.url, vaultID: session.vault.id)
        let open = OpenDrawing(session: session, drafts: drafts, target: Self.locked) { Self.drawn() }
        open.keep()
        open.finish()
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
    }
}
