import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// New Drawing from the menu of New Note (#1293): the drawing becomes a note of its own.
@MainActor
@Suite struct NewDrawingNoteTests {
    private static let png = DrawingFile.embedding(
        Data("strokes".utf8),
        in: Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!)!

    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        return session
    }

    @Test func theNoteIsMadeInTheFolderWithTheDrawingAndOpened() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Old.md", "# Old\n")
        let session = try await start(folder)
        defer { session.stop() }

        let path = await session.createDrawingNote(Self.png, in: "Projects", title: "Drawing")

        #expect(path == "Projects/Drawing.md")
        let text = try session.vault.readNote(at: "Projects/Drawing.md")
        #expect(text.contains("![[Drawing-"), "\(text)")
        #expect(text.contains(".sketch.png]]"), "\(text)")
        #expect(await eventually { session.openNote?.path == "Projects/Drawing.md" })
        let second = await session.createDrawingNote(Self.png, in: "Projects", title: "Drawing")
        #expect(second != nil && second != path)
    }

    @Test func theTopOfTheVaultIsAPlaceToo() async throws {
        let folder = try TempFolder()
        let session = try await start(folder)
        defer { session.stop() }
        #expect(await session.createDrawingNote(Self.png, in: "", title: "Drawing") == "Drawing.md")
    }

    @Test func anEmptyDrawingMakesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Old.md", "# Old\n")
        let session = try await start(folder)
        defer { session.stop() }

        #expect(await session.createDrawingNote(nil, in: "Projects", title: "Drawing") == nil)

        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("Projects").path)
                == ["Old.md"])
        #expect(session.attachmentFailure == nil)
    }

    @Test func aProtectedFolderTakesNoneAndTheAppSaysWhy() async throws {
        let folder = try TempFolder()
        try folder.write("Private/Old.md", "# Old\n")
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        let before = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.hasPrefix("Private")
        }.sorted()

        #expect(!session.offersNewDrawing(in: "Private"))
        #expect(session.attachmentFailure != nil)
        session.attachmentFailure = nil
        // Also when it became protected while the drawing was on the canvas.
        #expect(await session.createDrawingNote(Self.png, in: "Private", title: "Drawing") == nil)
        #expect(session.attachmentFailure != nil)

        let after = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.hasPrefix("Private")
        }.sorted()
        #expect(after == before)
        #expect(session.offersNewDrawing(in: ""))
    }

    @Test func anUnfinishedDrawingForAFolderIsKeptUnlessTheFolderIsProtected() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        try folder.write("Private/Old.md", "# Old\n")
        try folder.write("Open/Old.md", "# Old\n")
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        func kept() -> Int {
            (FileManager.default.enumerator(atPath: support.url.path)?.allObjects as? [String] ?? [])
                .filter { $0.hasSuffix(".png") }.count
        }

        let protected = OpenDrawing(session: session, drafts: drafts, newIn: "Private") { Self.png }
        protected.keep()
        #expect(kept() == 0)
        protected.finish()

        let open = OpenDrawing(session: session, drafts: drafts, newIn: "Open") { Self.png }
        open.keep()
        #expect(kept() == 1)
        open.finish()
        #expect(kept() == 0)
    }
}
