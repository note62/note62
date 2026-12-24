import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The vaults in the Documents folder of the app on iPhone and iPad (#1213).
@MainActor
struct VaultContainerTests {
    private let welcome = WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n")

    private func makeModel(
        documents: URL, store: InMemoryVaultStore, bookmarks: FakeBookmarks = FakeBookmarks()
    ) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service, container: VaultContainer(documents: documents),
            welcomeNote: { [welcome] in welcome }, watcherBackend: .polling(interval: 0.1))
    }

    @Test func aVaultInDocumentsIsFoundAfterTheContainerMoved() async throws {
        let before = try TempFolder()
        let after = try TempFolder()
        try before.write("Documents/Work/a.md")
        let documents = before.url.appendingPathComponent("Documents", isDirectory: true)
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()

        let first = makeModel(documents: documents, store: store, bookmarks: bookmarks)
        await first.open(folder: documents.appendingPathComponent("Work", isDirectory: true))
        #expect(first.session != nil)
        first.shutdown()
        #expect(bookmarks.made == 0)

        let moved = after.url.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.moveItem(at: documents, to: moved)
        let second = makeModel(documents: moved, store: store, bookmarks: bookmarks)
        #expect(second.listedRecents.map(\.name) == ["Work"])
        #expect(second.unlistedVaults.isEmpty)
        await second.restoreLastVault()
        let session = try #require(second.session)
        #expect(session.root.item(at: "a.md") != nil)
        #expect(second.container?.relativePath(of: session.vault.rootURL) == "Work")
        second.shutdown()
    }

    @Test func foldersInDocumentsAreListedAlsoWhenNotRemembered() throws {
        let documents = try TempFolder()
        try documents.write("Beta/a.md")
        try documents.write("Alpha/a.md")
        try documents.write(".Trash/Old/a.md")
        try documents.write("loose.md")
        let model = makeModel(documents: documents.url, store: InMemoryVaultStore())
        #expect(model.unlistedVaults.map(\.lastPathComponent) == ["Alpha", "Beta"])

        try documents.write("Gamma/a.md")
        model.refreshRecents()
        #expect(model.unlistedVaults.map(\.lastPathComponent) == ["Alpha", "Beta", "Gamma"])
    }

    @Test func aDeletedVaultOfDocumentsIsNotListed() async throws {
        let documents = try TempFolder()
        try documents.write("Work/a.md")
        let folder = documents.url.appendingPathComponent("Work", isDirectory: true)
        let store = InMemoryVaultStore()
        let model = makeModel(documents: documents.url, store: store)
        await model.open(folder: folder)
        #expect(model.listedRecents.count == 1)
        #expect(model.listedRecents.allSatisfy(model.isInContainer))
        model.closeVault()

        try FileManager.default.removeItem(at: folder)
        model.refreshRecents()
        #expect(model.listedRecents.isEmpty)
        #expect(model.unlistedVaults.isEmpty)
    }

    @Test func aVaultOutsideDocumentsIsRememberedAsBefore() async throws {
        let documents = try TempFolder()
        let outside = try TempFolder()
        try outside.write("a.md")
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let model = makeModel(documents: documents.url, store: store, bookmarks: bookmarks)
        await model.open(folder: outside.url)
        #expect(model.session != nil)
        #expect(bookmarks.made == 1)
        let recent = try #require(model.listedRecents.first)
        #expect(!model.isInContainer(recent))
        #expect(model.container?.relativePath(of: outside.url) == nil)
        model.shutdown()
    }

    @Test func aTakenNameAsksAndOpensThatVault() async throws {
        let documents = try TempFolder()
        try documents.write("Work/a.md", "kept\n")
        let service = VaultContainer(documents: documents.url).bookmarks(FakeBookmarks().service)
        let form = NewVaultModel(location: documents.url, fileSystem: .coordinated)
        form.name = "Work"
        #expect(await form.submitInBackground(bookmarks: service) == nil)
        #expect(form.existing != nil)
        let request = await form.openExistingInBackground(bookmarks: service)
        #expect(request?.isNew == false)
        #expect(request?.folder.lastPathComponent == "Work")
    }

    @Test func onlyPathsInsideDocumentsAreRelative() {
        let container = VaultContainer(documents: URL(filePath: "/container/Documents", directoryHint: .isDirectory))
        func path(_ text: String) -> String? { container.relativePath(of: URL(filePath: text)) }
        #expect(path("/container/Documents/Work") == "Work")
        #expect(path("/container/Documents") == nil)
        #expect(path("/container/Documents2/Work") == nil)
        #expect(path("/container/Documents/../Library") == nil)
        #expect(container.relativePath(ofBookmark: Data("note62-documents:../x".utf8)) == nil)
        #expect(container.relativePath(ofBookmark: Data("note62-documents:".utf8)) == nil)
    }
}
