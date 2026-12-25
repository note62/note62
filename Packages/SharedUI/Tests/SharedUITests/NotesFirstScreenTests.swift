import Testing

@testable import SharedUI

@Suite struct NotesFirstScreenTests {
    private let root = TreeItem(
        id: "", name: "Vault", kind: .folder,
        children: [
            TreeItem(id: "Folder", name: "Folder", kind: .folder, children: []),
            TreeItem(id: "a.md", name: "a.md", kind: .note),
            TreeItem(id: "photo.png", name: "photo.png", kind: .attachment),
        ])

    @Test func treeIcons() {
        #expect(root.children.map(\.treeIcon) == [.folder, .note, .photo])
    }
}
