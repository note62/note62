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
        item.kind == .note || item.isDiagram || item.isCSV || item.isDataFile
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
            favorites.apply(.add(path))
        } else {
            guard isFavorite(path) else { return }
            favorites.apply(.remove(path))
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
        favorites.apply(.move(path, before: target))
    }

    /// The drop of a favorite dragged in the list of the vault `source`. One of another vault is not taken: the same
    /// path is another note here.
    @discardableResult
    public func dropFavorite(_ path: String, fromVault source: UUID, before target: String?) -> Bool {
        guard source == vault.id else { return false }
        moveFavorite(path, before: target)
        return true
    }

    /// Reads `.note62/favorites.json`, at the start and when the section appears (a program or a synchronization
    /// may have changed it). Changes that are not written yet stay on top of what is read.
    public func refreshFavorites() async {
        guard !isStopped else { return }
        await favorites.refresh()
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
        await favorites.waitForWrite()
    }

    // MARK: - Paths follow the items

    /// The notes were renamed or moved (or a folder with them): the list follows. The change always goes to the
    /// hub, even when the list does not hold the path: the file may have been changed by another program or a
    /// synchronization, and it is applied to the file as it is (no file, nothing is written).
    func remapFavorites(_ moves: [(from: String, to: String)]) {
        favorites.apply(.follow(moves.map { FavoriteMove(from: $0.from, to: $0.to) }))
    }

    /// The item went to the trash (or was deleted): it is not a favorite any more, and it does not come back when
    /// the trash gives it back. Goes to the hub always, like ``remapFavorites(_:)``; every window of the vault calls
    /// it, and the change is the same each time.
    func forgetFavorites(under path: String) {
        favorites.apply(.removeUnder(path))
    }
}
