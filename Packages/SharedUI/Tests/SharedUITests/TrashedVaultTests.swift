import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A vault folder that was moved to the Trash is still reachable through its bookmark (#984). It must not open.
@MainActor
@Suite struct TrashedVaultTests {
    private let welcome = WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n")

    private func makeModel(store: InMemoryVaultStore, bookmarks: FakeBookmarks) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service, welcomeNote: { [welcome] in welcome },
            watcherBackend: .polling(interval: 0.1))
    }

    /// Opens a vault, closes it and moves its folder below `<base>/.Trashes/501/` (the Trash of a volume); the
    /// remembered bookmark follows the folder, as a real security-scoped bookmark does.
    private func trashedRecent(store: InMemoryVaultStore, bookmarks: FakeBookmarks) async throws -> RecentVault {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        model.closeVault()
        let trash = folder.url.deletingLastPathComponent().appendingPathComponent(
            ".Trashes/501/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appendingPathComponent(folder.url.lastPathComponent, isDirectory: true)
        try FileManager.default.moveItem(at: folder.url, to: moved)
        var recent = try #require(store.recents.first)
        recent.bookmark = try bookmarks.service.make(moved)
        store.recents = [recent]
        return recent
    }

    @Test func recentVaultInTheTrashDoesNotOpen() async throws {
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let recent = try await trashedRecent(store: store, bookmarks: bookmarks)
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(recent: recent)
        #expect(model.session == nil)
        #expect(model.failure == .inTrash(name: recent.name, vaultID: recent.id))
        // The entry stays, so the alert can offer to remove it and a restored folder opens again.
        #expect(model.recents.count == 1)
        #expect(model.trashedRecents == [recent.id])
    }

    @Test func userTrashFolderIsRecognizedThroughInjectedLocation() async throws {
        let trashFolder = try TempFolder()
        let outside = try TempFolder()
        let location = TrashLocation(roots: { [trashFolder.url] })
        #expect(location.contains(trashFolder.url.appendingPathComponent("Vault/sub")))
        #expect(location.contains(trashFolder.url))
        #expect(!location.contains(outside.url))
        // A sibling whose name only starts like the Trash is not inside it.
        let sibling = trashFolder.url.deletingLastPathComponent().appendingPathComponent(
            trashFolder.url.lastPathComponent + "-other")
        #expect(!location.contains(sibling))
        #expect(!TrashLocation.none.contains(trashFolder.url))
    }

    @Test func recentVaultInInjectedTrashDoesNotOpen() async throws {
        let trashFolder = try TempFolder()
        let folder = try TempFolder()
        try folder.write("a.md")
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let location = TrashLocation(roots: { [trashFolder.url] })
        let first = AppModel(
            store: store, bookmarks: bookmarks.service, trash: location, welcomeNote: { self.welcome },
            watcherBackend: .polling(interval: 0.1))
        await first.open(folder: folder.url)
        first.closeVault()
        let moved = trashFolder.url.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.moveItem(at: folder.url, to: moved)
        var recent = try #require(store.recents.first)
        recent.bookmark = try bookmarks.service.make(moved)
        store.recents = [recent]

        let model = AppModel(
            store: store, bookmarks: bookmarks.service, trash: location, welcomeNote: { self.welcome },
            watcherBackend: .polling(interval: 0.1))
        await model.refreshTrashedRecents()
        #expect(model.trashedRecents == [recent.id])
        await model.open(recent: recent)
        #expect(model.session == nil)
        #expect(model.failure == .inTrash(name: recent.name, vaultID: recent.id))
    }

    @Test func restoredFolderOpensAgain() async throws {
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        var recent = try await trashedRecent(store: store, bookmarks: bookmarks)
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(recent: recent)
        #expect(model.session == nil)
        // Restored in Finder: the bookmark resolves outside the Trash again.
        let inTrash = try #require(model.rememberedFolder(of: recent))
        let restored = FileManager.default.temporaryDirectory.appendingPathComponent(
            "note62-sharedui-tests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: inTrash, to: restored)
        defer { try? FileManager.default.removeItem(at: restored) }
        recent.bookmark = try bookmarks.service.make(restored)
        store.recents = [recent]
        model.refreshRecents()
        await model.open(recent: try #require(model.recents.first))
        #expect(model.session != nil)
        #expect(model.trashedRecents.isEmpty)
    }

    @Test func forgettingByIDRemovesTheEntry() async throws {
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let recent = try await trashedRecent(store: store, bookmarks: bookmarks)
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(recent: recent)
        model.forget(vaultID: recent.id)
        #expect(model.recents.isEmpty)
        #expect(store.recents.isEmpty)
        #expect(model.trashedRecents.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func openVaultMovedToTheTrashKeepsUnsavedText() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let model = makeModel(store: InMemoryVaultStore(), bookmarks: FakeBookmarks())
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let (note, buffer) = try #require(await openForEditing(session, "a.md"))
        buffer.type("typed text\n", in: note)
        let trash = folder.url.deletingLastPathComponent().appendingPathComponent(
            ".Trashes/501/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: folder.url, to: trash.appendingPathComponent(folder.url.lastPathComponent, isDirectory: true))

        // The user is told, but the vault stays open: closing it would lose the typed text.
        let told = await eventually { model.failure != nil }
        #expect(told)
        #expect(model.session === session)
        #expect(session.openNote?.editor.isDirty == true)
        model.shutdown()
    }

    @Test func openVaultMovedToTheTrashIsClosed() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let id = session.vault.id
        let trash = folder.url.deletingLastPathComponent().appendingPathComponent(
            ".Trashes/501/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let moved = trash.appendingPathComponent(folder.url.lastPathComponent, isDirectory: true)
        try FileManager.default.moveItem(at: folder.url, to: moved)

        let closed = await eventually { model.session == nil }
        #expect(closed)
        #expect(model.failure == .inTrash(name: folder.url.lastPathComponent, vaultID: id))
        #expect(model.trashedRecents == [id])
        // Nothing was written into the moved folder.
        let names = try FileManager.default.contentsOfDirectory(atPath: moved.path).filter { $0 != ".note62" }
        #expect(names == ["a.md"])
    }
}
