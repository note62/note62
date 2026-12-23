import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The link of the second version of a drawing (docs/05): where it goes in the note that showed the first one.
@Suite struct DrawingLinkTests {
    private func targets(_ text: String) -> Set<DrawingLink.Written> {
        DrawingLink.targets(in: text) { target, _ in target == "d.sketch.png" }
    }

    private func inserting(_ text: String, behind occurrence: Int? = 0) -> String {
        DrawingLink.inserting("![[new.sketch.png]]", into: text, behind: occurrence, of: targets(text))
    }

    @Test func itGoesOnItsOwnLineBehindTheEmbedInTheMiddleOfTheText() {
        #expect(
            inserting("a\n\nsee ![[d.sketch.png]] here\nb\n")
                == "a\n\nsee ![[d.sketch.png]] here\n![[new.sketch.png]]\nb\n")
    }

    @Test func ofMoreEmbedsItFollowsTheTappedOne() {
        let text = "![[d.sketch.png]]\n\nx\n\n![[d.sketch.png]]\n"
        #expect(inserting(text, behind: 1) == "![[d.sketch.png]]\n\nx\n\n![[d.sketch.png]]\n![[new.sketch.png]]\n")
        #expect(inserting(text, behind: 0) == "![[d.sketch.png]]\n![[new.sketch.png]]\n\nx\n\n![[d.sketch.png]]\n")
        // Fewer embeds than there were: behind the last one.
        #expect(inserting(text, behind: 5) == inserting(text, behind: 1))
    }

    @Test func withoutTheEmbedItGoesToTheEnd() {
        #expect(inserting("a ![[other.png]]\n\n") == "a ![[other.png]]\n\n![[new.sketch.png]]\n")
        #expect(inserting("") == "![[new.sketch.png]]\n")
        // Tapped in an embedded note: the note has no embed of its own that was edited.
        #expect(inserting("![[d.sketch.png]]\nz", behind: nil) == "![[d.sketch.png]]\nz\n\n![[new.sketch.png]]\n")
        // A link in code is no embed.
        #expect(inserting("`![[d.sketch.png]]`") == "`![[d.sketch.png]]`\n\n![[new.sketch.png]]\n")
    }

    @Test func aReferenceImageIsFoundWhereItIsUsed() {
        let text = "![one][D]\n\nx ![d] y\n\n[d]: d.sketch.png\n"
        #expect(targets(text) == [DrawingLink.Written(target: "d.sketch.png", isWikilink: false)])
        #expect(inserting(text, behind: 1) == "![one][D]\n\nx ![d] y\n![[new.sketch.png]]\n\n[d]: d.sketch.png\n")
        #expect(inserting(text, behind: 0) == "![one][D]\n![[new.sketch.png]]\n\nx ![d] y\n\n[d]: d.sketch.png\n")
    }

    @Test func aFootnoteCountsWhereThePreviewDrawsIt() {
        let text = "a[^1]\n\n[^1]: ![[d.sketch.png]]\n\n![[d.sketch.png]]\n"
        #expect(inserting(text, behind: 0) == text + "![[new.sketch.png]]\n")
        #expect(
            inserting(text, behind: 1)
                == "a[^1]\n\n[^1]: ![[d.sketch.png]]\n    ![[new.sketch.png]]\n\n![[d.sketch.png]]\n")
    }

    @Test func atTheEndItIsNotSwallowedByAnUnclosedBlock() {
        #expect(inserting("a\n\n```\ncode\n") == "a\n\n![[new.sketch.png]]\n\n```\ncode\n")
        #expect(inserting("a\n\n<!--\nhidden\n") == "a\n\n![[new.sketch.png]]\n\n<!--\nhidden\n")
        #expect(inserting("```\nc\n```\n") == "```\nc\n```\n\n![[new.sketch.png]]\n")
    }

    @Test func itStaysInTheListItemAndTheQuoteAndBehindTheTable() {
        #expect(inserting("- ![[d.sketch.png]]\n- b\n") == "- ![[d.sketch.png]]\n  ![[new.sketch.png]]\n- b\n")
        #expect(inserting("> ![[d.sketch.png]]\n") == "> ![[d.sketch.png]]\n> ![[new.sketch.png]]\n")
        #expect(
            inserting("| a |\n| --- |\n| ![[d.sketch.png]] |\n| c |\n")
                == "| a |\n| --- |\n| ![[d.sketch.png]] |\n| c |\n\n![[new.sketch.png]]\n")
    }
}

/// "Done" on a drawing that changed meanwhile: which note takes the link of the second version.
@MainActor @Suite struct DrawingSecondVersionTests {
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private static func drawn(_ byte: UInt8) -> Data { DrawingFile.embedding(Data([byte]), in: png)! }

    private let drawing = "attachments/d.sketch.png"
    private let copy = "attachments/d-2.sketch.png"

    /// Opens the note and the drawing on the canvas, then changes the file as another device would.
    private func edited(_ folder: TempFolder, text: String) async throws -> (VaultSession, EditableDrawing) {
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try Self.drawn(1).write(to: folder.url.appendingPathComponent(drawing))
        try folder.write("Plan.md", text)
        try folder.write("Other.md", "# Other\n")
        let session = try await makeSession(folder)
        session.select("Plan.md")
        _ = await eventually { session.openNote?.path == "Plan.md" }
        let opened = try #require(await session.drawingToEdit(at: drawing, occurrence: 0))
        try Self.drawn(2).write(to: folder.url.appendingPathComponent(drawing))
        return (session, opened)
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String? {
        String(bytes: try folder.read(path), encoding: .utf8)
    }

    private func save(_ session: VaultSession, _ opened: EditableDrawing) async -> DrawingSave {
        await session.saveDrawing(Self.drawn(3), over: opened, title: "Drawing")
    }

    @Test func theNoteChangedMeanwhileKeepsBothVersions() async throws {
        let folder = try TempFolder()
        let (session, opened) = try await edited(folder, text: "a\n![[d.sketch.png]]\nz\n")
        defer { session.stop() }
        let editor = try #require(session.openNote?.editor)
        editor.applyTextChange(to: editor.text.replacingOccurrences(of: "a\n!", with: "added\na\n!"))
        #expect(await save(session, opened) == .savedAsNew(copy, link: .note))
        #expect(
            session.openNote?.editor.text.contains("![[d.sketch.png]]\n![[d-2.sketch.png]]\nz\n") == true)
    }

    @Test func aClosedOrDeletedNoteLeavesTheLinkToTheInbox() async throws {
        for deletes in [false, true] {
            let folder = try TempFolder()
            let (session, opened) = try await edited(folder, text: "![[d.sketch.png]]\n")
            defer { session.stop() }
            if deletes {
                try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Plan.md"))
            } else {
                session.select("Other.md")
                _ = await eventually { session.openNote?.path == "Other.md" }
            }
            guard case .savedAsNew(copy, .inbox(let note)) = await save(session, opened) else {
                Issue.record("not linked from the Inbox")
                continue
            }
            #expect(try text(folder, note)?.contains("![[d-2.sketch.png]]") == true)
            if !deletes { #expect(try text(folder, "Plan.md") == "![[d.sketch.png]]\n") }
        }
    }

    @Test func aNoteRenamedInTheAppIsFollowed() async throws {
        let folder = try TempFolder()
        let (session, opened) = try await edited(folder, text: "![[d.sketch.png]]\n")
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Plan.md"), to: folder.url.appendingPathComponent("Done.md"))
        session.remapPaths([(from: "Plan.md", to: "Done.md")])
        #expect(await save(session, opened) == .savedAsNew(copy, link: .note))
        #expect(try text(folder, "Done.md") == "![[d.sketch.png]]\n![[d-2.sketch.png]]\n")
    }

    @Test func aMovedNoteWhoseRelativeLinkWasRewrittenStillHasItsEmbed() async throws {
        let folder = try TempFolder()
        let (session, opened) = try await edited(folder, text: "![](attachments/d.sketch.png)\nz\n")
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try folder.write("Sub/Plan.md", "![](../attachments/d.sketch.png)\nz\n")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Plan.md"))
        session.remapPaths([(from: "Plan.md", to: "Sub/Plan.md")])
        #expect(await save(session, opened) == .savedAsNew(copy, link: .note))
        #expect(try text(folder, "Sub/Plan.md")?.hasSuffix("]]\nz\n") == true)
        #expect(try text(folder, "Sub/Plan.md")?.hasPrefix("![](../attachments/d.sketch.png)\n!") == true)
    }

    @Test func aMarkdownImageOfTheSameTextThatShowsAnotherFileIsNotCounted() async throws {
        let folder = try TempFolder()
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Sub/attachments"), withIntermediateDirectories: true)
        try Self.drawn(9).write(to: folder.url.appendingPathComponent("Sub/" + drawing))
        let text = "![](attachments/d.sketch.png)\n\n![[attachments/d.sketch.png]]\n"
        try folder.write("Sub/Plan.md", text)
        let (session, _) = try await edited(folder, text: "root\n")
        defer { session.stop() }
        session.select("Sub/Plan.md")
        _ = await eventually { session.openNote?.path == "Sub/Plan.md" }
        let opened = try #require(await session.drawingToEdit(at: drawing, occurrence: 0))
        try Self.drawn(4).write(to: folder.url.appendingPathComponent(drawing))
        #expect(await save(session, opened) == .savedAsNew(copy, link: .note))
        let after = try #require(session.openNote?.editor.text)
        #expect(after.contains("![](attachments/d.sketch.png)\n\n![[attachments/d.sketch.png]]\n![["))
    }

    @Test func aNoteProtectedMeanwhileTakesNothing() async throws {
        let folder = try TempFolder()
        let (session, opened) = try await edited(folder, text: "![[d.sketch.png]]\n")
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Plan.md"))
        try folder.write("Plan.md.n62lock", "x")
        #expect(await save(session, opened) == .failed)
        #expect(session.attachmentFailure != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(copy).path))
    }
}
