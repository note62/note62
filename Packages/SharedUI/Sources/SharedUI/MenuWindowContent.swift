import Foundation
import IconKit
import IndexKit
import VaultKit

/// The window under the icon in the menu bar (issue #1303): which parts it shows and where the caret goes. Pure, so
/// it is tested without windows; `Note62-macOS` draws the window.
public enum MenuWindow {
    /// A part the user can turn off (Settings › Menu Bar). The header is always there.
    public enum Part: String, CaseIterable, Sendable {
        case search, note, tasks, favorites, recents

        /// Every part is shown until the user turns it off.
        public static let isEnabledByDefault = true

        /// The key of its setting in `UserDefaults`.
        public var storageKey: String { "menuWindow.show." + rawValue }
    }

    /// A list of notes of the window, which the button beside its heading opens in the sidebar of the app. The raw
    /// value is the one of the section of the sidebar.
    public enum ListSection: String, CaseIterable, Sendable {
        case favorites, recent
    }

    /// What the list of the favorites is read for: it is read again when any of this changes.
    public struct FavoritesKey: Equatable, Sendable {
        var paths: [String]
        /// The order chosen in the sidebar.
        var sort: String
        /// The times of the files, for the order by the last change.
        var revision: Int
        /// The habits, which have their own icon.
        var habits: Set<String>
    }

    /// What opened the window, or what is pressed while it is open.
    public enum Trigger: CaseIterable, Sendable {
        /// A click on the icon.
        case click
        case quickNoteShortcut
        case newTaskShortcut
        case searchShortcut

        /// The part the shortcut is for.
        var part: Part? {
            switch self {
            case .click: nil
            case .quickNoteShortcut: .note
            case .newTaskShortcut: .tasks
            case .searchShortcut: .search
            }
        }
    }

    /// Where the caret goes. ``newTask`` is the field of a new task, which belongs to the part of the tasks.
    public enum Focus: Equatable, Sendable {
        case search, note, newTask
    }

    /// The window as `trigger` opens it.
    public struct Layout: Equatable, Sendable {
        /// The parts shown under the header.
        public var parts: Set<Part>
        /// The only part is the one of a shortcut although it is turned off. With ``Part/tasks`` only the field of a
        /// new task is shown, without the list.
        public var isAlone: Bool
        /// Where the caret goes; `nil` nowhere.
        public var focus: Focus?
        /// Return closes the window after a task was added (⌘Return keeps it open).
        public var closesAfterAdding: Bool
    }

    /// What a shortcut or a click does.
    public enum Step: Equatable, Sendable {
        /// No window is open: open one.
        case show
        case close
        /// The open window has not the part of the shortcut: the window of the shortcut takes its place.
        case replace
        /// The open window stays and the caret goes to the field.
        case moveCaret(Focus)
    }

    /// What `trigger` does with the window that is `open` (`nil`: none). `caretIsInNote` also when the note part says
    /// why there is no editor, so there is nowhere for the caret to go.
    public static func step(for trigger: Trigger, open: Layout?, caretIsInNote: Bool) -> Step {
        guard let open else { return .show }
        guard let part = trigger.part else { return .close }
        guard open.parts.contains(part) else { return .replace }
        switch trigger {
        case .quickNoteShortcut: return caretIsInNote ? .close : .moveCaret(.note)
        case .newTaskShortcut: return .moveCaret(.newTask)
        case .searchShortcut: return .moveCaret(.search)
        case .click: return .close
        }
    }

    /// The parts that are turned on: all of them until the user turns one off.
    public static func enabledParts(_ defaults: UserDefaults = .standard) -> Set<Part> {
        Set(Part.allCases.filter { defaults.object(forKey: $0.storageKey) as? Bool ?? Part.isEnabledByDefault })
    }

    /// The window that `trigger` opens. A shortcut whose part is turned off shows only that part; the next click shows
    /// the usual window again.
    public static func layout(for trigger: Trigger, enabled: Set<Part>) -> Layout {
        let alone = trigger.part.map { !enabled.contains($0) } ?? false
        let parts = alone ? Set([trigger.part].compactMap { $0 }) : enabled
        let focus: Focus? =
            switch trigger {
            case .click: parts.contains(.note) ? .note : parts.contains(.search) ? .search : nil
            case .quickNoteShortcut: .note
            case .newTaskShortcut: .newTask
            case .searchShortcut: .search
            }
        return Layout(parts: parts, isAlone: alone, focus: focus, closesAfterAdding: trigger == .newTaskShortcut)
    }
}

/// The state of the synchronization in the header of the window, without a time.
public enum MenuWindowSyncState: Equatable, Sendable {
    case synchronized
    case synchronizing
    case failed(SyncFailure?)
    case conflicts(Int)
    /// Some files were left alone, so the vault is not fully synchronized.
    case incomplete

    /// `nil` without synchronization: the header says nothing about it, and has no "Synchronize Now".
    public init?(_ indicator: SyncIndicator, failure: SyncFailure? = nil, conflicts: Int = 0) {
        switch indicator {
        case .off: return nil
        case .synced: self = .synchronized
        case .syncing: self = .synchronizing
        case .error: self = .failed(failure)
        case .conflicts: self = .conflicts(conflicts)
        case .incomplete: self = .incomplete
        }
    }
}

/// A file in the lists "Favorites" and "Recent" of the window. A locked note has its name only, as in the sidebar.
public struct MenuWindowFile: Identifiable, Equatable, Sendable {
    /// The vault path, which opens it.
    public var path: String
    public var name: String
    public var icon: AppIcon
    public var isLocked: Bool
    public var id: String { path }
}

extension VaultSession {
    /// How many favorites and how many recent notes the window lists.
    public static let menuWindowListLimit = 4
    /// The order of the favorites chosen in the sidebar (`UserDefaults`).
    public nonisolated static let favoritesSortKey = "favoritesSort"

    public var menuWindowSyncState: MenuWindowSyncState? {
        sync.flatMap { MenuWindowSyncState($0.indicator, failure: $0.failure, conflicts: $0.openConflicts) }
    }

    /// The order of the favorites the user chose.
    nonisolated static func favoriteOrder(in defaults: UserDefaults) -> FavoriteOrder {
        defaults.string(forKey: favoritesSortKey).flatMap(FavoriteOrder.init(rawValue:)) ?? .custom
    }

    /// The first favorites, in the order the sidebar shows them.
    public func menuWindowFavorites(defaults: UserDefaults = .standard) async -> [MenuWindowFile] {
        let order = Self.favoriteOrder(in: defaults)
        let modified = order == .modified ? await modifiedDates(of: favoritePaths) : [:]
        return menuWindowFiles(sortedFavorites(by: order, modified: modified))
    }

    /// `sort` is the stored order of the favorites (``favoritesSortKey``).
    public func menuWindowFavoritesKey(sort: String) -> MenuWindow.FavoritesKey {
        MenuWindow.FavoritesKey(
            paths: favoritePaths, sort: sort, revision: indexRevision, habits: enrichmentJob.habits.paths)
    }

    /// The notes edited last, the newest first, by the rules of "Recent" of the sidebar (``shownRecentNotes(_:)``).
    public func menuWindowRecents(_ rows: [RecentlyEditedNote]) -> [MenuWindowFile] {
        menuWindowFiles(shownRecentNotes(rows).map(\.path))
    }

    private func menuWindowFiles(_ paths: [String]) -> [MenuWindowFile] {
        let items = paths.lazy.compactMap { path -> MenuWindowFile? in
            guard let item = self.root.item(at: path), item.kind != .folder else { return nil }
            let icon = self.noteIcon(item.favoriteIcon, atPath: path)
            return MenuWindowFile(path: path, name: item.displayName, icon: icon, isLocked: item.isLocked)
        }
        return Array(items.prefix(Self.menuWindowListLimit))
    }
}
