import EditorKit
import Foundation
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// Diagram, CSV, JSON and YAML files on the iPhone and iPad (#1164), played on the Mac with the abilities of those
/// devices.
@MainActor
@Suite struct TouchSourceFileTests {
    private static let phone = PlatformAbilities(showsViews: false, previewsFiles: true)
    private nonisolated static let edited = [
        "flow.mermaid", "seq.puml", "table.csv", "data.json", "conf.yaml", "conf.yml",
    ]
    private nonisolated static let viewed = ["page.html", "feed.xml", "picture.png", "picture.png.n62lock"]

    private final class Opened {
        var paths: [String] = []
    }

    private func makeSession(_ folder: TempFolder) async throws -> (VaultSession, Opened) {
        let session = try await makeIndexedSession(folder)
        session.abilities = Self.phone
        let opened = Opened()
        // As the iOS app wires it.
        session.attachmentOpener = { [weak session] path in
            if session?.openInEditor(path) != true { opened.paths.append(path) }
        }
        return (session, opened)
    }

    @Test(arguments: edited)
    func aSourceFileOpensInTheEditor(path: String) async throws {
        let folder = try TempFolder()
        try folder.write(path, "a: 1\n")
        let (session, opened) = try await makeSession(folder)
        defer { session.stop() }
        #expect(!session.opensInViewer(path))
        session.attachmentOpener?(path)
        #expect(await eventually { session.openNote?.path == path })
        #expect(opened.paths.isEmpty)
        #expect(session.openNote?.isPlainText == true)
    }

    @Test(arguments: viewed)
    func otherFilesStayInTheViewer(path: String) async throws {
        let folder = try TempFolder()
        try folder.write(path, "x\n")
        let (session, opened) = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.opensInViewer(path))
        session.attachmentOpener?(path)
        session.open(path)
        #expect(opened.paths == [path, path])
        #expect(session.openNotePath == nil)
    }

    @Test func theListOfAFolderShowsTheNotesAndTheSourceFiles() async throws {
        let folder = try TempFolder()
        for name in ["a.md", "table.csv", "flow.mmd", "picture.png", "Sub/b.json"] { try folder.write(name, "x\n") }
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.root.childDocuments.map(\.id) == ["a.md", "flow.mmd", "table.csv"])
    }

    // As on the Mac: a file that ended with a line end keeps one, a file without it stays without.
    @Test(arguments: [
        ("a,b\r\n1,2\r\n", "a,b\r\n1,2\r\nx\r\n"), ("a,b\n1,2", "a,b\n1,2x"),
        ("\u{FEFF}a,b\n1,2\n", "\u{FEFF}a,b\n1,2\nx\n"),
    ])
    func savingKeepsLineEndsTheLastLineAndTheByteOrderMark(text: String, expected: String) async throws {
        let folder = try TempFolder()
        try folder.writeBytes("table.csv", Array(text.utf8))
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        session.open("table.csv")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        note.flushNow()
        let saved = try Data(contentsOf: folder.url.appendingPathComponent("table.csv"))
        #expect(Array(saved) == Array(expected.utf8))
    }

    @Test func aFileThatIsNotTextIsNotEditedButCanStillBeViewed() async throws {
        let folder = try TempFolder()
        try folder.writeBytes("table.csv", [0xC3, 0x28, 0x0A])
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        session.open("table.csv")
        #expect(await eventually { if case .failed = session.note { true } else { false } })
        #expect(session.openNote == nil)
        #expect(session.offersViewer(for: .notUTF8, at: "table.csv"))
        #expect(session.offersViewer(for: .tooLarge, at: "table.csv"))
        #expect(!session.offersViewer(for: .notFound, at: "table.csv"))
    }

    @Test func aChangeOnTheDiskWhileEditingIsAConflict() async throws {
        let folder = try TempFolder()
        try folder.write("data.json", "{}\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .seconds(60))
        await session.start()
        defer { session.stop() }
        session.abilities = Self.phone
        session.open("data.json")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("mine", in: note)
        try folder.write("data.json", "{\"theirs\": 1}\n")
        #expect(await eventually { note.conflict != nil })
    }

    @Test func theEditorIsSetUpForTheKindOfTheFile() throws {
        let folder = try TempFolder()
        try folder.write("data.json", "{}\n")
        let vault = try Vault.open(at: folder.url)
        let base = EditorConfiguration(theme: .note62)
        let json = base.editing(OpenNote(vault: vault, path: "data.json", text: "{}", autosaveDelay: .seconds(60)))
        #expect(json.isPlainText)
        #expect(json.codeLanguage != nil)
        #expect(!json.isCSV)
        let csv = base.editing(OpenNote(vault: vault, path: "t.csv", text: "", autosaveDelay: .seconds(60)))
        #expect(csv.isCSV)
        let note = base.editing(OpenNote(vault: vault, path: "a.md", text: "", autosaveDelay: .seconds(60)))
        #expect(!note.isPlainText)
    }
}
