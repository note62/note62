import Foundation
import Testing

/// Guards #1002: the folder context menu offers New Note above New Diagram, and the dialog it opens targets the
/// clicked folder (`row.id`), not the default new-note folder.
@Suite("Folder context menu: New Note")
struct FolderMenuNewNoteSourceTests {
    private static func folderCase() throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot
            .appendingPathComponent("Apps/Note62-macOS/SidebarView.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(text.range(of: "func singleContextMenu(for row: TreeRow)"))
        let rest = text[start.upperBound...]
        let folder = try #require(rest.range(of: "case .folder:"))
        return String(rest[folder.upperBound...].prefix(600))
    }

    @Test("New Note comes before New Diagram and targets the clicked folder")
    func newNoteTargetsClickedFolder() throws {
        let text = try Self.folderCase()
        let note = try #require(text.range(of: "Button(\"New Note…\")"))
        let diagram = try #require(text.range(of: "Menu(\"New Diagram\")"))
        #expect(note.lowerBound < diagram.lowerBound)
        #expect(text.contains("session.newItemModel(.note, in: row.id)"))
    }

    @Test("New Folder follows New Note and creates the folder inside the clicked one")
    func newFolderTargetsClickedFolder() throws {
        let text = try Self.folderCase()
        let note = try #require(text.range(of: "Button(\"New Note…\")"))
        let folder = try #require(text.range(of: "Button(\"New Folder\")"))
        let diagram = try #require(text.range(of: "Menu(\"New Diagram\")"))
        #expect(note.lowerBound < folder.lowerBound)
        #expect(folder.lowerBound < diagram.lowerBound)
        #expect(text.contains("session.createFolder(named: name, in: row.id)"))
    }
}
