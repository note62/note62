import Foundation
import Observation
import VaultKit

/// Why the favorites cannot be shown or saved (the section of the sidebar tells it).
public enum FavoritesProblem: Equatable, Sendable {
    /// `.note62/favorites.json` is not valid or is of a newer version: it is left as it is and the list is not
    /// changed until the user fixes the file.
    case unreadable(String)
    /// The list could not be written; it stays in the window and is written with the next change.
    case writeFailed(String)
}

/// The state of the favorites that ``VaultSession`` keeps (`VaultSession.swift` has no room for more). The list
/// shown is what the file had when it was last read or written (`base`) with the changes that are not written yet
/// (`pending`) on top of it. The changes stay until the file has taken them.
@MainActor
@Observable
final class FavoritesTracking {
    private(set) var list = FavoritesList()
    var problem: FavoritesProblem?
    /// What the file had when it was last read or written.
    private(set) var base = FavoritesList()
    /// The changes made in this window that the file has not taken yet.
    private(set) var pending: [FavoritesChange] = []
    /// The revision of `base` (`FavoritesStore`): a snapshot with a lower one is older and is ignored.
    @ObservationIgnored private(set) var revision = 0
    @ObservationIgnored var writeTask: Task<Void, Never>?

    func append(_ change: FavoritesChange) {
        pending.append(change)
        list.apply(change)
    }

    /// Takes the snapshot of the file unless this window has a newer one. Returns whether it was taken.
    @discardableResult
    func setBase(_ new: FavoritesList, revision: Int) -> Bool {
        guard revision >= self.revision else { return false }
        base = new
        self.revision = revision
        recompute()
        return true
    }

    /// The first `count` changes were written. A result that finished after a newer one is not shown: the newer
    /// one has these changes in it already.
    func didWrite(_ count: Int, result: FavoritesList, revision: Int) {
        pending.removeFirst(count)
        if !setBase(result, revision: revision) { recompute() }
    }

    func dropPending() {
        pending = []
        recompute()
    }

    private func recompute() {
        var result = base
        for change in pending { result.apply(change) }
        list = result
    }
}

extension VaultSession {
    // MARK: - Favorites (docs/09)

    /// The favorite items that exist, in the order of the list (the user's order). A path that is gone from the
    /// tree (deleted outside the app) is not shown.
    public var favoritePaths: [String] {
        favorites.list.paths.filter { path in
            guard let item = root.item(at: path) else { return false }
            return Self.canBeFavorite(item)
        }
    }

    /// Why the favorites cannot be used, `nil` when they work.
    public var favoritesProblem: FavoritesProblem? { favorites.problem }

    /// The list is read and may be changed (the file is not one this version must not replace).
    public var canChangeFavorites: Bool {
        if case .unreadable = favorites.problem { return false }
        return true
    }

    /// Notes and files of diagrams can be favorites; folders, attachments and views cannot (yet).
    nonisolated static func canBeFavorite(_ item: TreeItem) -> Bool {
        item.kind == .note || item.isDiagram
    }

    public func canFavorite(_ path: String) -> Bool {
        root.item(at: path).map(Self.canBeFavorite) ?? false
    }

    public func isFavorite(_ path: String) -> Bool {
        favorites.list.contains(path)
    }

    /// Adds the item to the favorites or takes it out. Does nothing for what cannot be a favorite, or while the
    /// file of favorites cannot be replaced.
    public func setFavorite(_ path: String, _ favorite: Bool) {
        guard canChangeFavorites else { return }
        if favorite {
            guard canFavorite(path), !isFavorite(path) else { return }
            change(.add(path))
        } else {
            guard isFavorite(path) else { return }
            change(.remove(path))
        }
    }

    public func toggleFavorite(_ path: String) {
        setFavorite(path, !isFavorite(path))
    }

    /// Puts the favorite in front of another one (the drag), or at the end when `target` is `nil`.
    public func moveFavorite(_ path: String, before target: String?) {
        var list = favorites.list
        list.move(path, before: target)
        guard list != favorites.list else { return }
        change(.move(path, before: target))
    }

    /// Reads `.note62/favorites.json`, at the start and when the section appears (another window or a program
    /// may have changed it). Changes of this window that are not written yet stay on top of what is read, and
    /// so does the message that they could not be written.
    public func refreshFavorites() async {
        guard favorites.writeTask == nil else { return }
        let store = FavoritesStore(vault: vault)
        let (state, revision) = await OffMain.job { store.snapshot() }.value
        // A write of this window that started meanwhile is newer than this read.
        guard favorites.writeTask == nil, !isStopped else { return }
        switch state {
        case .missing:
            adoptFavorites(FavoritesList(), revision: revision)
        case .list(let list):
            adoptFavorites(list, revision: revision)
        case .invalid(let reason):
            favorites.dropPending()
            favorites.setBase(FavoritesList(), revision: revision)
            favorites.problem = .unreadable(reason)
        }
    }

    /// The file has this list: the changes that wait come on top of it. Without waiting changes the list is the
    /// file, so a message about a failed write goes.
    func adoptFavorites(_ list: FavoritesList, revision: Int) {
        guard favorites.setBase(list, revision: revision) else { return }
        if favorites.pending.isEmpty { favorites.problem = nil }
    }

    /// The favorites in the given order, with the names the tree shows (`modified` is from ``modifiedDates(of:)``).
    public func sortedFavorites(by order: FavoriteOrder, modified: [String: Date] = [:]) -> [String] {
        FavoritesList(paths: favoritePaths).sorted(by: order, modified: modified) { [root] in
            root.item(at: $0)?.displayName ?? $0
        }
    }

    /// The times of the last change of the files, for the order by the last change.
    public func modifiedDates(of paths: [String]) async -> [String: Date] {
        let root = vault.rootURL
        return await OffMain.job {
            var dates: [String: Date] = [:]
            for path in paths {
                let url = root.appendingPathComponent(path)
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                if let date = values?.contentModificationDate { dates[path] = date }
            }
            return dates
        }.value
    }

    /// Waits until the list that was changed is on disk.
    func waitForFavoritesWrite() async {
        await favorites.writeTask?.value
    }

    // MARK: - Paths follow the items

    /// The notes were renamed or moved (or a folder with them): the list follows. The change always goes to the
    /// store, even when this window's copy does not hold the path: the file may have been changed by another
    /// program or a synchronization, and it is applied to the file as it is (no file, nothing is written).
    ///
    /// The other windows of the vault do not see the move themselves. One that has changes waiting (a write that
    /// failed, or one on its way) gets the same change behind them, so that it does not save the old path later.
    func remapFavorites(_ moves: [(from: String, to: String)]) {
        let follow = FavoritesChange.follow(moves.map { FavoriteMove(from: $0.from, to: $0.to) })
        change(follow)
        for window in siblingSessions() where !window.favorites.pending.isEmpty { window.change(follow) }
    }

    /// The item went to the trash (or was deleted): it is not a favorite any more, and it does not come back when
    /// the trash gives it back. Goes to the store always, like ``remapFavorites(_:)``. The other windows of the
    /// vault learn of the trash themselves (`itemWasTrashed`), and put the same change behind their waiting ones.
    func forgetFavorites(under path: String) {
        change(.removeUnder(path))
    }

    // MARK: - Writing

    /// Takes a change into the list and writes it. Nothing happens while the file cannot be replaced.
    private func change(_ change: FavoritesChange) {
        guard canChangeFavorites else { return }
        favorites.append(change)
        persistFavorites()
    }

    /// Writes the waiting changes off the main thread, one batch after another until none is left. Each batch is
    /// applied to the file as it is then (`FavoritesStore.update`), so another window's changes are kept. A batch
    /// that fails stays, with the message, and is tried again with the next change.
    private func persistFavorites() {
        guard favorites.writeTask == nil else { return }
        favorites.writeTask = Task { [weak self] in
            while let self, !self.favorites.pending.isEmpty {
                let batch = self.favorites.pending
                let store = FavoritesStore(vault: self.vault)
                do {
                    let result = try await OffMain.job { try store.update(applying: batch) }.value
                    self.favorites.didWrite(batch.count, result: result.list, revision: result.revision)
                    if self.favorites.pending.isEmpty { self.favorites.problem = nil }
                    self.shareFavorites(result.list, revision: result.revision)
                } catch FavoritesError.unreadable(let reason) {
                    self.favorites.dropPending()
                    self.favorites.problem = .unreadable(reason)
                    break
                } catch {
                    self.favorites.problem = .writeFailed((error as NSError).localizedDescription)
                    break
                }
            }
            self?.favorites.writeTask = nil
        }
    }

    /// The other windows of the vault learn what the file has now (their own waiting changes stay on top of it).
    private func shareFavorites(_ list: FavoritesList, revision: Int) {
        for window in siblingSessions() {
            window.adoptFavorites(list, revision: revision)
        }
    }
}
