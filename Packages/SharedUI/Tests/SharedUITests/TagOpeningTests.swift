import Foundation
import Testing

@testable import EditorKit
@testable import SharedUI

/// A tag in the text of a note opens the notes with it (docs/03, "Tags in the text"): the editor and the preview
/// hand the name to the window through one hook of the session.
@MainActor
@Suite struct TagOpeningTests {
    @Test func theEditorOfANoteHandsItsTagToTheWindow() async throws {
        let folder = try TempFolder()
        try Data("#kolo\n".utf8).write(to: folder.url.appendingPathComponent("A.md"))
        let session = try await makeSession(folder)
        defer { session.stop() }
        var opened: [String] = []
        session.tagOpener = { opened.append($0) }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let editor = try #require(session.openNote?.editor)
        let at = (editor.text as NSString).range(of: "#kolo").location
        let tag = try #require(editor.tag(under: at + 1))
        editor.open(tag)
        #expect(opened == ["kolo"])
    }

    @Test func aPlainTextFileHasNoTags() async throws {
        let folder = try TempFolder()
        try Data("a #kolo\n".utf8).write(to: folder.url.appendingPathComponent("data.csv"))
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.tagOpener = { _ in }
        session.open("data.csv")
        #expect(await eventually { session.openNote?.path == "data.csv" })
        let editor = try #require(session.openNote?.editor)
        #expect(editor.tag(under: 3) == nil)
    }

    @Test func aTagOfThePreviewReachesTheWindow() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        var opened: [String] = []
        session.tagOpener = { opened.append($0) }
        let host = PreviewHost()
        host.session = session
        host.preview(host.controller, openTag: "Area/Sub")
        #expect(opened == ["Area/Sub"])
    }

    @Test func aTagOfAFileOutsideTheVaultDoesNothing() async throws {
        let folder = try TempFolder()
        let outside = try TempFolder()
        let file = outside.url.appendingPathComponent("B.md")
        try Data("#kolo\n".utf8).write(to: file)
        let session = try await makeSession(folder)
        defer { session.stop() }
        var opened: [String] = []
        session.tagOpener = { opened.append($0) }
        #expect(await session.showExternalFile(file) == nil)
        let host = PreviewHost()
        host.session = session
        host.preview(host.controller, openTag: "kolo")
        #expect(opened.isEmpty)
    }
}
