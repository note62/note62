import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct FavoritesListTests {
    @Test func addsAtTheEndOnceAndRemoves() {
        var list = FavoritesList()
        list.add("A.md")
        list.add("Work/B.md")
        list.add("A.md")
        #expect(list.paths == ["A.md", "Work/B.md"])
        list.remove("A.md")
        #expect(list.paths == ["Work/B.md"] && !list.contains("A.md") && list.contains("Work/B.md"))
    }

    @Test func comparesPathsByNFC() {
        var list = FavoritesList(paths: ["Caf\u{65}\u{301}.md"])
        #expect(list.paths == ["Caf\u{E9}.md"])
        #expect(list.contains("Caf\u{E9}.md"))
        list.add("Caf\u{E9}.md")
        #expect(list.paths.count == 1)
    }

    @Test func reordersByMovingBeforeAnotherOrToTheEnd() {
        var list = FavoritesList(paths: ["A.md", "B.md", "C.md"])
        list.move("C.md", before: "A.md")
        #expect(list.paths == ["C.md", "A.md", "B.md"])
        list.move("C.md", before: nil)
        #expect(list.paths == ["A.md", "B.md", "C.md"])
        list.move("A.md", before: "C.md")
        #expect(list.paths == ["B.md", "A.md", "C.md"])
        // Unknown paths and a move onto itself change nothing.
        list.move("X.md", before: "A.md")
        list.move("A.md", before: "X.md")
        list.move("A.md", before: "A.md")
        #expect(list.paths == ["B.md", "A.md", "C.md"])
    }

    @Test func sortsByNameAndByTheLastChange() {
        let list = FavoritesList(paths: ["z/Beta.md", "Alpha.md", "Work/note 10.md", "Work/note 2.md"])
        #expect(list.sorted(by: .custom) == list.paths)
        #expect(list.sorted(by: .name) == ["Alpha.md", "z/Beta.md", "Work/note 2.md", "Work/note 10.md"])
        let old = Date(timeIntervalSince1970: 1000)
        let new = Date(timeIntervalSince1970: 2000)
        // The newest first, a path without a time last, equal times keep the order of the list.
        let modified = ["Alpha.md": old, "Work/note 2.md": new, "Work/note 10.md": old]
        #expect(
            list.sorted(by: .modified, modified: modified) == [
                "Work/note 2.md", "Alpha.md", "Work/note 10.md", "z/Beta.md",
            ])
    }

    @Test func followsARenameAndAMoveOfANote() {
        var list = FavoritesList(paths: ["A.md", "Work/B.md"])
        list.apply(moves: [(from: "A.md", to: "Archive/A2.md")])
        #expect(list.paths == ["Archive/A2.md", "Work/B.md"])
    }

    @Test func followsARenameAndAMoveOfAFolder() {
        var list = FavoritesList(paths: ["Work/B.md", "Work/Deep/C.md", "Workshop/D.md", "Other.md"])
        list.apply(moves: [(from: "Work", to: "Projects/Work2")])
        #expect(list.paths == ["Projects/Work2/B.md", "Projects/Work2/Deep/C.md", "Workshop/D.md", "Other.md"])
    }

    @Test func aMoveOntoAnotherFavoriteKeepsOne() {
        var list = FavoritesList(paths: ["A.md", "B.md"])
        list.apply(moves: [(from: "A.md", to: "B.md")])
        #expect(list.paths == ["B.md"])
    }

    @Test func removesAnItemAndWhatLiesInIt() {
        var list = FavoritesList(paths: ["Work/B.md", "Work/Deep/C.md", "Workshop/D.md"])
        list.remove(under: "Work")
        #expect(list.paths == ["Workshop/D.md"])
    }
}

@Suite struct FavoritesStoreTests {
    private func store() throws -> (FavoritesStore, TempFolder) {
        let folder = try TempFolder()
        return (FavoritesStore(vault: try Vault.open(at: folder.url)), folder)
    }

    private func file(_ folder: TempFolder) -> URL {
        folder.url.appendingPathComponent(".note62/favorites.json")
    }

    @Test func writingTheSameListAgainDoesNotRewriteTheFile() throws {
        let (store, folder) = try store()
        try store.write(FavoritesList(paths: ["B.md", "A.md"]))
        let bytes = try Data(contentsOf: file(folder))
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file(folder).path)
        try store.write(FavoritesList(paths: ["B.md", "A.md"]))
        #expect(try Data(contentsOf: file(folder)) == bytes)
        let attributes = try FileManager.default.attributesOfItem(atPath: file(folder).path)
        #expect(attributes[.modificationDate] as? Date == old)
    }

    @Test func aVaultWithoutTheFileHasNoFavorites() throws {
        let (store, _) = try store()
        #expect(store.read() == .missing)
    }

    @Test func writesTheVersionAndThePathsInOrderAndReadsThemBack() throws {
        let (store, folder) = try store()
        try store.write(FavoritesList(paths: ["B.md", "Work/A.md"]))
        let text = try String(contentsOf: file(folder), encoding: .utf8)
        #expect(text.contains("\"version\" : 1") && text.hasSuffix("\n"))
        #expect(store.read() == .list(FavoritesList(paths: ["B.md", "Work/A.md"])))
        // Written again, the file is replaced and no temporary file stays beside it.
        try store.write(FavoritesList(paths: ["Work/A.md"]))
        #expect(store.read() == .list(FavoritesList(paths: ["Work/A.md"])))
        let names = try FileManager.default.contentsOfDirectory(atPath: file(folder).deletingLastPathComponent().path)
        #expect(names.filter { $0.hasPrefix("favorites") } == ["favorites.json"])
    }

    @Test func aFileThatIsNotValidIsReportedAndNeverReplaced() throws {
        let (store, folder) = try store()
        try FileManager.default.createDirectory(
            at: file(folder).deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["not json", "{\"version\": 2, \"paths\": [\"A.md\"]}", "{\"paths\": [\"A.md\"]}", "[]"] {
            try text.write(to: file(folder), atomically: true, encoding: .utf8)
            guard case .invalid = store.read() else {
                Issue.record("\(text) was read")
                continue
            }
            #expect(throws: FavoritesError.self) { try store.write(FavoritesList(paths: ["B.md"])) }
            #expect(try String(contentsOf: file(folder), encoding: .utf8) == text)
        }
    }
}

@MainActor
@Suite struct FavoritesSessionTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        try await makeIndexedSession(folder)
    }

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n\nSee [[Garden]].\n")
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Work/Todo.md", "Todo\n")
        try folder.write("Work/Flow.mermaid", "graph TD; A-->B\n")
        try folder.write("Work/Photo.png", "png")
        return folder
    }

    private func saved(_ folder: TempFolder) throws -> FavoritesFileState {
        FavoritesStore(vault: try Vault.open(at: folder.url)).read()
    }

    @Test func addsRemovesAndWritesTheFile() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.setFavorite("Garden.md", true)
        session.toggleFavorite("Work/Todo.md")
        session.setFavorite("Work/Flow.mermaid", true)
        // A folder and an attachment cannot be favorites.
        session.setFavorite("Work", true)
        session.setFavorite("Work/Photo.png", true)
        await session.waitForFavoritesWrite()
        #expect(session.favoritePaths == ["Garden.md", "Work/Todo.md", "Work/Flow.mermaid"])
        #expect(try saved(folder) == .list(FavoritesList(paths: session.favoritePaths)))
        session.toggleFavorite("Garden.md")
        #expect(!session.isFavorite("Garden.md"))
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Work/Todo.md", "Work/Flow.mermaid"])))
    }

    @Test func theListIsReadWhenTheVaultOpens() async throws {
        let folder = try vaultFolder()
        try FavoritesStore(vault: Vault.open(at: folder.url)).write(FavoritesList(paths: ["Work/Todo.md", "Gone.md"]))
        let session = try await session(folder)
        defer { session.stop() }
        // A path that is not in the tree is not shown.
        #expect(session.favoritePaths == ["Work/Todo.md"])
        #expect(session.favoritesProblem == nil)
    }

    @Test func movesAndSortsTheFavorites() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        for path in ["Work/Todo.md", "Inbox.md", "Garden.md"] { session.setFavorite(path, true) }
        session.moveFavorite("Garden.md", before: "Work/Todo.md")
        #expect(session.favoritePaths == ["Garden.md", "Work/Todo.md", "Inbox.md"])
        #expect(session.sortedFavorites(by: .name) == ["Garden.md", "Inbox.md", "Work/Todo.md"])
        let dates = await session.modifiedDates(of: session.favoritePaths)
        #expect(dates.count == 3)
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Garden.md", "Work/Todo.md", "Inbox.md"])))
    }

    @Test func aRenameAndAMoveOfANoteAndOfAFolderRewriteThePaths() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        for path in ["Garden.md", "Work/Todo.md"] { session.setFavorite(path, true) }
        let rename = try #require(session.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        #expect(session.favoritePaths == ["Orchard.md", "Work/Todo.md"])
        let folderRename = try #require(session.renameModel(for: "Work"))
        folderRename.name = "Job"
        await folderRename.submit()
        if case .preview = folderRename.phase { await folderRename.confirm() }
        #expect(session.favoritePaths == ["Orchard.md", "Job/Todo.md"])
        let move = try #require(session.moveModel(for: "Orchard.md", into: "Job"))
        await move.submit()
        if case .preview = move.phase { await move.confirm() }
        #expect(session.favoritePaths == ["Job/Orchard.md", "Job/Todo.md"])
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Job/Orchard.md", "Job/Todo.md"])))
    }

    @Test func theTrashTakesAFavoriteAwayAndTheRestoreDoesNotBringItBack() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        for path in ["Garden.md", "Work/Todo.md", "Work/Flow.mermaid"] { session.setFavorite(path, true) }
        _ = try await session.moveToTrash("Garden.md")
        #expect(session.favoritePaths == ["Work/Todo.md", "Work/Flow.mermaid"])
        _ = try await session.moveToTrash("Work")
        #expect(session.favoritePaths.isEmpty)
        try await session.restoreLastTrashed()
        #expect(session.favoritePaths.isEmpty && !session.isFavorite("Work/Todo.md"))
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .missing || saved(folder) == .list(FavoritesList()))
    }

    @Test func anInvalidFileIsLeftAloneAndTheSessionRefusesChanges() async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/favorites.json", "{\"version\": 9, \"paths\": [\"Garden.md\"]}")
        let session = try await session(folder)
        defer { session.stop() }
        guard case .unreadable? = session.favoritesProblem else {
            Issue.record("no problem: \(String(describing: session.favoritesProblem))")
            return
        }
        #expect(!session.canChangeFavorites && session.favoritePaths.isEmpty)
        session.setFavorite("Inbox.md", true)
        await session.waitForFavoritesWrite()
        #expect(!session.isFavorite("Inbox.md"))
        let text = try String(contentsOf: folder.url.appendingPathComponent(".note62/favorites.json"), encoding: .utf8)
        #expect(text == "{\"version\": 9, \"paths\": [\"Garden.md\"]}")
    }

    @Test func twoWindowsChangingTheListAtTheSameTimeKeepBothChanges() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.setFavorite("Garden.md", true)
        second.setFavorite("Inbox.md", true)
        await first.waitForFavoritesWrite()
        await second.waitForFavoritesWrite()
        guard case .list(let list) = try saved(folder) else {
            Issue.record("no list on disk")
            return
        }
        #expect(Set(list.paths) == ["Garden.md", "Inbox.md"])
        // A third change from the first window does not drop the one of the second.
        first.setFavorite("Work/Todo.md", true)
        await first.waitForFavoritesWrite()
        guard case .list(let more) = try saved(folder) else {
            Issue.record("no list on disk")
            return
        }
        #expect(Set(more.paths) == ["Garden.md", "Inbox.md", "Work/Todo.md"])
    }

    @Test func aFailedWriteKeepsTheChangeAndNeitherARefreshNorASiblingDropsIt() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let metadata = folder.url.appendingPathComponent(".note62")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: metadata.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path) }
        session.setFavorite("Garden.md", true)
        await session.waitForFavoritesWrite()
        guard case .writeFailed? = session.favoritesProblem else {
            Issue.record("the failure is not shown: \(String(describing: session.favoritesProblem))")
            return
        }
        // Reopening the section reads the file, which has nothing: the change is not lost and the message stays.
        await session.refreshFavorites()
        #expect(session.favoritePaths == ["Garden.md"])
        guard case .writeFailed? = session.favoritesProblem else {
            Issue.record("the message went")
            return
        }
        // A sibling window that writes successfully does not replace it either.
        let sibling = try await self.session(folder)
        defer { sibling.stop() }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path)
        sibling.setFavorite("Inbox.md", true)
        await sibling.waitForFavoritesWrite()
        #expect(session.favoritePaths.contains("Garden.md"))
        // The next change writes the waiting one too, and the message goes.
        session.setFavorite("Work/Todo.md", true)
        await session.waitForFavoritesWrite()
        #expect(session.favoritesProblem == nil)
        guard case .list(let list) = try saved(folder) else {
            Issue.record("no list on disk")
            return
        }
        #expect(Set(list.paths) == ["Garden.md", "Inbox.md", "Work/Todo.md"])
    }

    @Test func aFileChangedOutsideTheSessionStillFollowsARenameAndTheTrash() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        // Another program (or a synchronization) wrote the file; this window has not read it.
        let store = FavoritesStore(vault: try Vault.open(at: folder.url))
        try store.write(FavoritesList(paths: ["Garden.md", "Work/Todo.md"]))
        let rename = try #require(session.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Orchard.md", "Work/Todo.md"])))
        try store.write(FavoritesList(paths: ["Orchard.md", "Work/Todo.md", "Inbox.md"]))
        _ = try await session.moveToTrash("Inbox.md")
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Orchard.md", "Work/Todo.md"])))
    }

    @Test func aRenameInAVaultWithoutFavoritesWritesNothing() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let rename = try #require(session.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        await session.waitForFavoritesWrite()
        #expect(try saved(folder) == .missing)
    }

    /// A window whose write failed keeps `.add(path)` waiting; the other window then renames or trashes the item.
    private func windowWithAFailedAdd(
        _ folder: TempFolder, path: String
    ) async throws -> (VaultSession, () throws -> Void) {
        let window = try await session(folder)
        let metadata = folder.url.appendingPathComponent(".note62")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: metadata.path)
        window.setFavorite(path, true)
        await window.waitForFavoritesWrite()
        guard case .writeFailed? = window.favoritesProblem else {
            Issue.record("the write did not fail")
            return (window, {})
        }
        return (
            window, { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path) }
        )
    }

    @Test func aWaitingChangeOfAnotherWindowFollowsARenameAndAFolderMove() async throws {
        let folder = try vaultFolder()
        let (other, allowWriting) = try await windowWithAFailedAdd(folder, path: "Garden.md")
        let (third, _) = try await windowWithAFailedAdd(folder, path: "Work/Todo.md")
        defer {
            other.stop()
            third.stop()
        }
        let acting = try await session(folder)
        defer { acting.stop() }
        try allowWriting()
        let rename = try #require(acting.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        let move = try #require(acting.renameModel(for: "Work"))
        move.name = "Job"
        await move.submit()
        if case .preview = move.phase { await move.confirm() }
        for window in [acting, other, third] { await window.waitForFavoritesWrite() }
        guard case .list(let list) = try saved(folder) else {
            Issue.record("no list on disk")
            return
        }
        #expect(Set(list.paths) == ["Orchard.md", "Job/Todo.md"])
    }

    @Test func aWaitingChangeOfAnotherWindowIsDroppedWhenTheFolderGoesToTheTrash() async throws {
        let folder = try vaultFolder()
        let (other, allowWriting) = try await windowWithAFailedAdd(folder, path: "Work/Todo.md")
        defer { other.stop() }
        let acting = try await session(folder)
        defer { acting.stop() }
        try allowWriting()
        _ = try await acting.moveToTrash("Work")
        await other.waitForFavoritesWrite()
        await acting.waitForFavoritesWrite()
        #expect(try saved(folder) == .missing || saved(folder) == .list(FavoritesList()))
        #expect(!other.isFavorite("Work/Todo.md"))
    }

    @Test func aWaitingRemovalIsNotLostWhenAnotherWindowRenamesTheNote() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let acting = try await session(folder)
        defer {
            first.stop()
            acting.stop()
        }
        first.setFavorite("Garden.md", true)
        await first.waitForFavoritesWrite()
        let metadata = folder.url.appendingPathComponent(".note62")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: metadata.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path) }
        first.setFavorite("Garden.md", false)
        await first.waitForFavoritesWrite()
        let rename = try #require(acting.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        await acting.waitForFavoritesWrite()
        // Both windows show it as it is: not a favorite, neither under the old name nor under the new one.
        #expect(!first.isFavorite("Garden.md") && !first.isFavorite("Orchard.md"))
        #expect(!acting.isFavorite("Orchard.md") && acting.favoritePaths.isEmpty)
        guard case .writeFailed? = acting.favoritesProblem else {
            Issue.record("the failure went")
            return
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path)
        acting.setFavorite("Inbox.md", true)
        await acting.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Inbox.md"])))
        #expect(acting.favoritesProblem == nil && first.favoritesProblem == nil)
    }

    /// #1556: both vaults have favorites of the same paths.
    @Test func aFavoriteOfAnotherVaultDoesNotChangeTheOrder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        for path in ["Work/Todo.md", "Garden.md"] { session.setFavorite(path, true) }
        #expect(!session.dropFavorite("Garden.md", fromVault: UUID(), before: "Work/Todo.md"))
        #expect(!session.dropFavorite("Work/Todo.md", fromVault: UUID(), before: nil))
        #expect(session.favoritePaths == ["Work/Todo.md", "Garden.md"])
        #expect(session.dropFavorite("Garden.md", fromVault: session.vault.id, before: "Work/Todo.md"))
        #expect(session.favoritePaths == ["Garden.md", "Work/Todo.md"])
    }

    @Test func waitingMovesRemovalsAndRenamesApplyInTheOrderTheyWereMade() async throws {
        let folder = try vaultFolder()
        try FavoritesStore(vault: Vault.open(at: folder.url)).write(
            FavoritesList(paths: ["Garden.md", "Inbox.md", "Work/Todo.md"]))
        let first = try await session(folder)
        let acting = try await session(folder)
        defer {
            first.stop()
            acting.stop()
        }
        let metadata = folder.url.appendingPathComponent(".note62")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: metadata.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path) }
        first.moveFavorite("Work/Todo.md", before: "Garden.md")
        first.setFavorite("Inbox.md", false)
        let rename = try #require(acting.renameModel(for: "Garden.md"))
        rename.name = "Orchard"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        let folderRename = try #require(acting.renameModel(for: "Work"))
        folderRename.name = "Job"
        await folderRename.submit()
        if case .preview = folderRename.phase { await folderRename.confirm() }
        await first.waitForFavoritesWrite()
        #expect(first.favorites.list.paths == ["Job/Todo.md", "Orchard.md"])
        guard case .writeFailed? = first.favoritesProblem else {
            Issue.record("the failure is not shown")
            return
        }
        // A refresh does not take them back to what the file has.
        await first.refreshFavorites()
        #expect(first.favorites.list.paths == ["Job/Todo.md", "Orchard.md"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: metadata.path)
        first.setFavorite("Inbox.md", true)
        await first.waitForFavoritesWrite()
        #expect(try saved(folder) == .list(FavoritesList(paths: ["Job/Todo.md", "Orchard.md", "Inbox.md"])))
        #expect(first.favoritesProblem == nil)
    }
}
