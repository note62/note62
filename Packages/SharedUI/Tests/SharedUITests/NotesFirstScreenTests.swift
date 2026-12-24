import SwiftUI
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

    @Test func firstScreenHasEveryFileButNoFolder() {
        let files = root.listedDocuments(order: .nameAscending, pinned: [], editedOnly: false)
        #expect(files.map(\.id) == ["a.md", "b.md", "photo.png"])
    }

    @Test func listOfAFolderLeavesOutAttachments() {
        let files = root.listedDocuments(order: .nameAscending, pinned: [], editedOnly: true)
        #expect(files.map(\.id) == ["a.md", "b.md"])
    }

    @Test func sortOrderAndPinsApply() {
        let files = root.listedDocuments(order: .nameDescending, pinned: ["a.md"], editedOnly: false)
        #expect(files.map(\.id) == ["a.md", "photo.png", "b.md"])
    }

    @Test func treeIcons() {
        #expect(root.children.map(\.treeIcon) == [.folder, .note, .note, .photo])
    }

    @Test func noteOfTheVaultGoesBackToTheFirstScreen() {
        #expect(PhoneNotesStack.path(for: .detail, showsList: false) == [.note])
        #expect(PhoneNotesStack.path(for: .content, showsList: false) == [])
    }

    @Test func noteOfAFolderGoesBackToItsList() {
        #expect(PhoneNotesStack.path(for: .detail, showsList: true) == [.list, .note])
        #expect(PhoneNotesStack.path(for: .content, showsList: true) == [.list])
        #expect(PhoneNotesStack.path(for: .sidebar, showsList: true) == [])
    }

    @Test func goingBackChoosesTheColumn() {
        #expect(PhoneNotesStack.column(for: []) == .sidebar)
        #expect(PhoneNotesStack.column(for: [.list]) == .content)
        #expect(PhoneNotesStack.column(for: [.note]) == .detail)
        #expect(PhoneNotesStack.column(for: [.list, .note]) == .detail)
    }

    @Test func rowOfTheTablet() {
        #expect(!OutsideFoldersRow.isShown(count: 0, isSelected: false, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 1, isSelected: false, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 0, isSelected: true, isDragging: false))
        #expect(OutsideFoldersRow.isShown(count: 0, isSelected: false, isDragging: true))
    }
}
