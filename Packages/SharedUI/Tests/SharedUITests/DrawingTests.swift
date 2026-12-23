import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Drawings on iOS (docs/05): what a tap opens, storing, overwriting with a conflict, drafts and the picture.
@MainActor @Suite struct DrawingTests {
    private static let moment: Date = {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 12, 10, 15, 30)
        return Calendar.gregorianLocal.date(from: parts) ?? Date()
    }()

    /// A 1×1 PNG.
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private static func drawn(_ strokes: Data) -> Data { DrawingFile.embedding(strokes, in: png)! }

    private func opened(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("Plan.md", "# Plan\n\ntail\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await makeSession(folder)
        session.now = { Self.moment }
        session.select("Plan.md")
        _ = await eventually { session.openNote?.path == "Plan.md" }
        return session
    }

    private let stored = "attachments/Drawing-2026-12-10-1530.sketch.png"

    @Test func aNewDrawingIsStoredUnderItsNameAndLinkedAtTheCaret() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let file = Self.drawn(Data([1, 2, 3]))
        #expect(await session.insertDrawing(file, into: "Plan.md", name: "Drawing"))
        #expect(try Data(contentsOf: folder.url.appendingPathComponent(stored)) == file)
        #expect(session.openNote?.editor.text.contains("![[Drawing-2026-12-10-1530.sketch.png]]") == true)
    }

    @Test func aDrawingOfAClosedNoteGoesToTheInboxAndAProtectedNoteTakesNone() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md.n62lock", "x")
        let session = try await opened(folder)
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        #expect(await session.insertDrawing(Self.drawn(Data([1])), into: "Plan.md", name: "Drawing"))
        #expect(session.capturedElsewhere != nil)
        #expect(session.openNote?.editor.text.contains("![[") == false)

        session.capturedElsewhere = nil
        #expect(await !session.insertDrawing(Self.drawn(Data([1])), into: "Secret.md", name: "Drawing"))
        #expect(session.attachmentFailure != nil)
    }

    @Test func aTapOpensADrawingAndLeavesOtherPictures() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        #expect(await session.insertDrawing(Self.drawn(Data([9, 8])), into: "Plan.md", name: "Drawing"))
        #expect(await session.insertDrawing(Self.png, into: "Plan.md", name: "Photo"))
        #expect(await session.drawingToEdit(at: stored)?.drawing == Data([9, 8]))
        #expect(await session.drawingToEdit(at: "attachments/Photo-2026-12-10-1530.sketch.png") == nil)
        #expect(await session.drawingToEdit(at: "attachments/missing.sketch.png") == nil)
        #expect(await session.drawingToEdit(at: "Plan.md") == nil)
    }

    @Test func doneOverwritesTheFileUnlessItChangedOrDisappeared() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        #expect(await session.insertDrawing(Self.drawn(Data([1])), into: "Plan.md", name: "Drawing"))
        let url = folder.url.appendingPathComponent(stored)
        var redrawn = 0
        session.drawingOverwritten = { redrawn += 1 }

        let first = try #require(await session.drawingToEdit(at: stored))
        #expect(await session.saveDrawing(Self.drawn(Data([2])), over: first, title: "Drawing") == .overwritten)
        #expect(try Data(contentsOf: url) == Self.drawn(Data([2])))
        #expect(redrawn == 1)

        // The same request again: the file is not the one that was opened any more.
        let copy = "attachments/Drawing-2026-12-10-1530-2.sketch.png"
        let changed = await session.saveDrawing(Self.drawn(Data([3])), over: first, title: "Drawing")
        #expect(changed == .savedAsNew(copy, link: .note))
        #expect(try Data(contentsOf: url) == Self.drawn(Data([2])))

        let second = try #require(await session.drawingToEdit(at: stored))
        try FileManager.default.removeItem(at: url)
        let removed = await session.saveDrawing(Self.drawn(Data([4])), over: second, title: "Drawing")
        guard case .savedAsNew(let path, _) = removed else {
            Issue.record("a removed drawing was not saved as a new file")
            return
        }
        #expect(try Data(contentsOf: folder.url.appendingPathComponent(path)) == Self.drawn(Data([4])))
    }

    @Test func aDraftWithNothingLeftToKeepIsRemoved() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let id = UUID()
        drafts.keep(Self.drawn(Data([5])), id: id)
        drafts.keep(nil, id: id)  // everything was erased or undone before the next background
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)
    }

    @Test func aDraftBecomesANoteOfTheInboxOnce() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let id = UUID()
        drafts.keep(Self.drawn(Data([5])), id: id)
        drafts.discard(id: id)
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)
        drafts.keep(Self.drawn(Data([5])), id: id)
        #expect(await drafts.recover(into: session, name: "Drawing").count == 1)
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)
    }
}
