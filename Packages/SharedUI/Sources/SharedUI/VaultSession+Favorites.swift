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

/// The state of the favorites that ``VaultSession`` keeps (`VaultSession.swift` has no room for more).
@MainActor
@Observable
final class FavoritesTracking {
    var list = FavoritesList()
    var problem: FavoritesProblem?
    /// The list was changed and is not on disk yet.
    @ObservationIgnored var writeRequested = false
    @ObservationIgnored var writeTask: Task<Void, Never>?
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
            guard canFavorite(path) else { return }
            favorites.list.add(path)
        } else {
            favorites.list.remove(path)
        }
        persistFavorites()
    }

    public func toggleFavorite(_ path: String) {
        setFavorite(path, !isFavorite(path))
    }

    /// Puts the favorite in front of another one (the drag), or at the end when `target` is `nil`.
    public func moveFavorite(_ path: String, before target: String?) {
        guard canChangeFavorites else { return }
        var list = favorites.list
        list.move(path, before: target)
        guard list != favorites.list else { return }
        favorites.list = list
        persistFavorites()
    }

    /// Reads `.note62/favorites.json`, at the start and when the section appears (another window or a program
    /// may have changed it). A list that waits to be written is not replaced.
    public func refreshFavorites() async {
        guard favorites.writeTask == nil, !favorites.writeRequested else { return }
        let store = FavoritesStore(vault: vault)
        let state = await OffMain.job { store.read() }.value
        // A change made while the file was read is newer than what was read.
        guard favorites.writeTask == nil, !favorites.writeRequested, !isStopped else { return }
        switch state {
        case .missing:
            favorites.list = FavoritesList()
            favorites.problem = nil
        case .list(let list):
            favorites.list = list
            favorites.problem = nil
        case .invalid(let reason):
            favorites.list = FavoritesList()
            favorites.problem = .unreadable(reason)
        }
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
                if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    dates[path] = date
                }
            }
            return dates
        }.value
    }

    /// Waits until the list that was changed is on disk.
    func waitForFavoritesWrite() async {
        await favorites.writeTask?.value
    }

    // MARK: - Paths follow the items

    /// The notes were renamed or moved (or a folder with them): the list follows.
    func remapFavorites(_ moves: [(from: String, to: String)]) {
        var list = favorites.list
        list.apply(moves: moves)
        guard list != favorites.list, canChangeFavorites else { return }
        favorites.list = list
        persistFavorites()
    }

    /// The item went to the trash (or was deleted): it is not a favorite any more, and it does not come back when
    /// the trash gives it back.
    func forgetFavorites(under path: String) {
        var list = favorites.list
        list.remove(under: path)
        guard list != favorites.list, canChangeFavorites else { return }
        favorites.list = list
        persistFavorites()
    }

    // MARK: - Writing

    /// Writes the list off the main thread; changes that come meanwhile are written after it, so the file ends
    /// with the last one.
    private func persistFavorites() {
        favorites.writeRequested = true
        guard favorites.writeTask == nil else { return }
        favorites.writeTask = Task { [weak self] in
            while let self, self.favorites.writeRequested {
                self.favorites.writeRequested = false
                let list = self.favorites.list
                let store = FavoritesStore(vault: self.vault)
                do {
                    try await OffMain.job { try store.write(list) }.value
                    if case .writeFailed = self.favorites.problem { self.favorites.problem = nil }
                    self.shareFavorites(list)
                } catch let error as FavoritesError {
                    if case .unreadable(let reason) = error { self.favorites.problem = .unreadable(reason) }
                } catch {
                    self.favorites.problem = .writeFailed((error as NSError).localizedDescription)
                }
            }
            self?.favorites.writeTask = nil
        }
    }

    /// The other windows of the vault show what was written.
    private func shareFavorites(_ list: FavoritesList) {
        for window in siblingSessions() where window.favorites.writeTask == nil && !window.favorites.writeRequested {
            window.favorites.list = list
            window.favorites.problem = nil
        }
    }
}
