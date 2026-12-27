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

        #expect(filesContaining("N62LOCK", below: container.url).count == 1)
        #expect(filesContaining(marker, below: container.url).isEmpty)
        #expect(filesContaining(marker, below: folder.url).isEmpty)

        // The next start keeps it: still locked, only the public key is used.
        let notes = await drafts.recover(into: session, name: "Drawing")

        #expect(notes == ["Secret – Drawing.md.n62lock"])
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)
        try await session.locks.unlock(password: "pw")
        let drawings = try FileManager.default.contentsOfDirectory(
            atPath: folder.url.appendingPathComponent("attachments").path)
        let stored = try #require(drawings.first)
        #expect(drawings.count == 1 && stored.hasSuffix(".sketch.png.n62lock"))
        #expect(await session.protectedAttachmentContent(at: "attachments/" + stored) == .data(Self.drawn()))
    }

    /// The note was locked while its drawing was edited and the file changed: the new version is not lost in a file
    /// nothing links.
    @Test func aSecondVersionForALockedNoteGetsAProtectedNote() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await addDrawing(folder, session)
        let drawing = try #require(await session.drawingToEdit(at: path))
        try folder.writeBytes(path + ".n62lock", Array("changed elsewhere".utf8))
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        let saved = await session.saveDrawing(Self.drawn("-mine"), over: drawing, title: "Drawing")

        let second = String(path.dropLast(".sketch.png".count)) + "-2.sketch.png"
        #expect(saved == .savedAsNew(second, link: .protectedNote("Secret – Drawing.md.n62lock")))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(!folder.exists("Inbox"))
    }

    /// The drawing of a readable note that was protected while it was edited.
    @Test func aDrawingOfANoteProtectedMeanwhileIsKeptEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        session.open("Public.md")
        #expect(await eventually { session.openNote?.path == "Public.md" })
        #expect(await session.insertDrawing(Self.drawn(), into: "Public.md", name: "Drawing"))
        session.openNote?.flushNow()
        let attachments = folder.url.appendingPathComponent("attachments")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: attachments.path).first)
        let drawing = try #require(await session.drawingToEdit(at: "attachments/" + name))
        try await session.lockNote("Public.md")

        let saved = await session.saveDrawing(Self.drawn("-new"), over: drawing, title: "Drawing")

        guard case .savedAsNew(_, link: .protectedNote(let note)) = saved else {
            Issue.record("\(saved)")
            return
        }
        #expect(note == "Public – Drawing.md.n62lock")
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    /// The container is Base64: a protected drawing near the limit is bigger on the disk than a readable one may be.
    @Test func theFileOfAProtectedDrawingMayBeAsBigAsItsContainer() {
        #expect(
            VaultSession.drawingReadLimit(isProtected: true)
                >= LockedFile.maximumContainerSize(forPlainSize: LockedAttachment.maximumPlainSize))
        #expect(VaultSession.drawingReadLimit(isProtected: false) == DrawingFile.maximumFileSize)
    }

    /// A readable note shows an encrypted drawing: the second version is never named in it.
    @Test func aSecondVersionIsNotLinkedInAReadableNote() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let path = try await addDrawing(folder, session)
        try folder.write("Public.md", "![[\(path)]]\n")
        await session.reload()
        session.open("Public.md")
        #expect(await eventually { session.openNote?.path == "Public.md" })
        let drawing = try #require(await session.drawingToEdit(at: path))
        try folder.writeBytes(path + ".n62lock", Array("changed elsewhere".utf8))

        let saved = await session.saveDrawing(Self.drawn("-mine"), over: drawing, title: "Drawing")

        guard case .savedAsNew(_, link: .protectedNote) = saved else {
            Issue.record("\(saved)")
            return
        }
        session.openNote?.flushNow()
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Public.md"), encoding: .utf8)
                == "![[\(path)]]\n")
    }

    /// Protected while the canvas was open and then not any more: only the latest draft stays.
    @Test func aReadableDraftReplacesTheEncryptedOneOfTheSameDrawing() async throws {
        let (folder, session) = try await start()
        // The keys are in the folder: it stays until the end.
        defer { withExtendedLifetime(folder) { session.stop() } }
        let container = try TempFolder()
        let drafts = DrawingDrafts(applicationSupport: container.url, vaultID: session.vault.id)
        let id = UUID()
        drafts.keepEncrypted(Self.drawn(), id: id, beside: "Plan.md", to: try session.locks.publicKey())

        #expect(drafts.keep(Self.drawn("-later"), id: id))

        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(filesContaining("Plan.md", below: container.url).isEmpty)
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
