import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct FolderRowsTests {
    private func tree(_ build: (TempFolder) throws -> Void) throws -> TreeItem {
        let folder = try TempFolder()
        try build(folder)
        let vault = try Vault.open(at: folder.url)
        return try #require(vault.scan().root.map { TreeItem(node: $0) })
    }

    @Test func listsOnlyFolders() throws {
        let root = try tree { folder in
            try folder.write("a.md")
            try folder.write("image.png")
            try folder.write("Inbox/b.md")
            try folder.write("Projects/Garden/c.md")
        }
        let rows = root.folderRows(expanded: [])
        #expect(rows.map(\.id) == ["Inbox", "Projects"])
        #expect(rows.map(\.isExpandable) == [false, true])
        #expect(rows.allSatisfy { $0.depth == 0 && !$0.isExpanded })
    }

    @Test func expandedFoldersShowTheirSubfolders() throws {
        let root = try tree { folder in
            try folder.write("Projects/Garden/c.md")
            try folder.write("Projects/Garden/Beds/d.md")
            try folder.write("Projects/Bike/e.md")
        }
        let rows = root.folderRows(expanded: ["Projects", "Projects/Garden"])
        #expect(rows.map(\.id) == ["Projects", "Projects/Bike", "Projects/Garden", "Projects/Garden/Beds"])
        #expect(rows.map(\.depth) == [0, 1, 1, 2])
        #expect(rows.map(\.isExpanded) == [true, false, true, false])
    }

    @Test func attachmentFolderIsHiddenUnlessAsked() throws {
        let root = try tree { folder in
            try folder.write("Notes/a.md")
            try folder.write("attachments/image.png")
            try folder.write("Notes/attachments/image2.png")
        }
        #expect(root.folderRows(expanded: ["Notes"]).map(\.id) == ["Notes"])
        let shown = root.folderRows(expanded: ["Notes"], showsAttachmentFolders: true)
        #expect(shown.map(\.id) == ["attachments", "Notes", "Notes/attachments"])
    }

    @Test func dotFoldersAreNotListed() throws {
        let root = try tree { folder in
            try folder.write("Notes/a.md")
            try folder.write(".obsidian/app.json")
            try folder.write("Notes/.github/x.md")
        }
        #expect(root.folderRows(expanded: ["Notes"]).map(\.id) == ["Notes"])
        #expect(root.folderRows(expanded: ["Notes"]).first?.isExpandable == false)
    }

    @Test func childDocumentsAreTheNotesOfOneFolder() throws {
        let root = try tree { folder in
            try folder.write("a.md")
            try folder.write("image.png")
            try folder.write("Sub/b.md")
        }
        #expect(root.childDocuments.map(\.id) == ["a.md"])
        #expect(root.item(at: "Sub")?.childDocuments.map(\.id) == ["Sub/b.md"])
    }
}
