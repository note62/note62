import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct TreeItemTests {
    private func tree(_ folder: TempFolder) throws -> TreeItem {
        let vault = try Vault.open(at: folder.url)
        return try #require(vault.scan().root.map { TreeItem(node: $0) })
    }

    @Test func showsFoldersNotesAndAttachments() throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        try folder.write("image.png")
        try folder.write("Sub/b.md")
        try folder.write("Sub/data.json")
        try folder.write(".DS_Store")
        try folder.write("Sub/.hidden")
        let root = try tree(folder)
        #expect(root.children.map(\.id) == ["Sub", "a.md", "image.png"])
        #expect(root.item(at: "Sub")?.children.map(\.id) == ["Sub/b.md", "Sub/data.json"])
        #expect(root.item(at: "image.png")?.kind == .attachment)
        #expect(root.noteCount == 2)
        #expect(root.filePaths == ["a.md", "image.png", "Sub/b.md", "Sub/data.json"])
    }

    @Test func hidesDotFoldersAtEveryLevel() throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        try folder.write(".obsidian/app.json")
        try folder.write(".obsidian/notes/x.md")
        try folder.write("Sub/.github/workflow.md")
        try folder.write("Sub/.hidden")
        try folder.write("Sub/b.md")
        try folder.write("Sub/Inner/c.md")
        let root = try tree(folder)
        #expect(root.children.map(\.id) == ["Sub", "a.md"])
        #expect(root.item(at: "Sub")?.children.map(\.id) == ["Sub/Inner", "Sub/b.md"])
        #expect(root.item(at: ".obsidian") == nil)
        #expect(root.item(at: "Sub/.github") == nil)
        #expect(root.filePaths == ["a.md", "Sub/b.md", "Sub/Inner/c.md"])
    }

    @Test func foldersFirstThenNaturalOrder() throws {
        let folder = try TempFolder()
        for name in ["10.md", "2.md", "b.md", "A.md", "Ž.md"] { try folder.write(name) }
        try folder.write("zeta/x.md")
        try folder.write("Alpha/x.md")
        let root = try tree(folder)
        #expect(root.children.map(\.id) == ["Alpha", "zeta", "2.md", "10.md", "A.md", "b.md", "Ž.md"])
    }

    @Test func ignoredItemsAreLeftOut() throws {
        let folder = try TempFolder()
        try folder.write("keep.md")
        try folder.write(".trash/old.md")
        try folder.write(".DS_Store")
        try folder.write("secret/hidden.md")
        try folder.write(".note62/settings.json", "{\"ignore\": [\"secret/\"]}")
        let root = try tree(folder)
        #expect(root.children.map(\.id) == ["keep.md"])
    }

    @Test func displayNameDropsExtensionOfNotes() {
        #expect(TreeItem(id: "a/Plan.md", name: "Plan.md", kind: .note).displayName == "Plan")
        #expect(TreeItem(id: "Plan.v2", name: "Plan.v2", kind: .folder).displayName == "Plan.v2")
    }

    @Test func replacingInsertsReplacesAndRemoves() throws {
        let folder = try TempFolder()
        try folder.write("Sub/b.md")
        try folder.write("a.md")
        let root = try tree(folder)

        let added = TreeItem(id: "Sub/c.md", name: "c.md", kind: .note)
        let inserted = try #require(root.replacing(path: "Sub/c.md", with: added))
        #expect(inserted.item(at: "Sub")?.children.map(\.id) == ["Sub/b.md", "Sub/c.md"])

        let removed = try #require(inserted.replacing(path: "Sub/b.md", with: nil))
        #expect(removed.item(at: "Sub")?.children.map(\.id) == ["Sub/c.md"])
        #expect(removed.item(at: "a.md") != nil)

        let empty = try #require(root.replacing(path: "", with: nil))
        #expect(empty.children.isEmpty)
    }

    @Test func replacingUnderMissingFolderFails() throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let root = try tree(folder)
        let note = TreeItem(id: "New/x.md", name: "x.md", kind: .note)
        #expect(root.replacing(path: "New/x.md", with: note) == nil)
    }

    @Test func pathsAreComparedByNFC() {
        let decomposed = "Cafe\u{301}.md"
        let root = TreeItem(
            id: "", name: "r", kind: .folder,
            children: [TreeItem(id: "Café.md", name: "Café.md", kind: .note)])
        #expect(root.item(at: decomposed) != nil)
        #expect(root.notePaths.contains(VaultPath.normalized(decomposed)))
    }

    @Test func largeTreeBuildsAndSplices() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(3000) { "f\($0 % 30)/note \($0).md" }
        let root = try tree(folder)
        #expect(root.noteCount == 3000)
        let spliced = try #require(root.replacing(path: "f1", with: nil))
        #expect(spliced.noteCount == 2900)
    }
}
