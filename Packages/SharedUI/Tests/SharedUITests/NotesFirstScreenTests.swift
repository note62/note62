import Testing

@testable import SharedUI

@Suite struct NotesFirstScreenTests {
    private let root = TreeItem(
        id: "", name: "Vault", kind: .folder,
        children: [
            TreeItem(id: "Folder", name: "Folder", kind: .folder, children: []),
            TreeItem(id: "a.md", name: "a.md", kind: .note),
            TreeItem(id: "b.md", name: "b.md", kind: .note),
            TreeItem(id: "photo.png", name: "photo.png", kind: .attachment),
        ])

    @Test func listOfAFolderLeavesOutAttachments() {
        let files = root.listedDocuments(order: .nameAscending, pinned: [])
        #expect(files.map(\.id) == ["a.md", "b.md"])
    }

    @Test func sortOrderAndPinsApply() {
        let files = root.listedDocuments(order: .nameDescending, pinned: ["a.md"])
        #expect(files.map(\.id) == ["a.md", "b.md"])
    }

    @Test func treeIcons() {
        #expect(root.children.map(\.treeIcon) == [.folder, .note, .note, .photo])
    }

    @Test func rowOfTheTablet() {
        #expect(!OutsideFoldersRow.isShown(count: 0, isSelected: false, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 1, isSelected: false, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 0, isSelected: true, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 0, isSelected: false, isDragging: true))
    }
}
