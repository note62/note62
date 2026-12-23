import EditorKit
import Foundation
import VaultKit

/// Which note belongs to which tab of the phone. The vault has one open note, but every tab keeps its own
/// content: a tab that shows a note remembers it, and when the tab is chosen again that note is opened again.
public struct NoteTabMemory<Tab: Hashable & Sendable>: Sendable {
    private var paths: [Tab: String] = [:]
    /// The line a job of the tab wanted to show (0-based), until the tab is chosen and shows it.
    private var lines: [Tab: NoteLine] = [:]
    /// The view a tab shows in place of a note.
    private var views: [Tab: ViewTarget] = [:]

    public init() {}

    /// The tab shows `path` (a note was opened in it), or no note any more (`nil`: it is back at a list).
    public mutating func record(_ path: String?, for tab: Tab) {
        paths[tab] = path
        lines[tab] = nil
        views[tab] = nil
    }

    /// The tab shows a view.
    public mutating func record(view: ViewTarget, for tab: Tab) {
        record(nil, for: tab)
        views[tab] = view
    }

    /// A job of a tab that was not on screen opened `path` (at `line`, 0-based, when it has one): the tab keeps both
    /// until it is chosen again.
    public mutating func park(_ path: String, line: NoteLine?, for tab: Tab) {
        paths[tab] = path
        lines[tab] = line
        views[tab] = nil
    }

    /// The open note changed while `tab` was on screen (a link followed, a note opened from the note): a tab that
    /// shows a note remembers the new one; a tab at its list stays as it is.
    public mutating func noteChanged(to path: String?, in tab: Tab) {
        guard paths[tab] != nil || views[tab] != nil, let path else { return }
        if paths[tab] != path { lines[tab] = nil }
        paths[tab] = path
        views[tab] = nil
    }

    /// The note the tab shows, if any.
    public func path(for tab: Tab) -> String? { paths[tab] }

    /// The note to open when `tab` is chosen: its own, unless that one is the open note already.
    public func noteToOpen(whenChoosing tab: Tab, current: String?) -> String? {
        guard let path = paths[tab] else { return nil }
        if let current, VaultPath.normalized(current) == VaultPath.normalized(path) { return nil }
        return path
    }

    /// What choosing a tab does with its remembered note.
    public enum Restoration: Equatable, Sendable {
        /// The tab shows no note, or the open one is its note already.
        case nothing
        /// The view is to be shown again.
        case view(ViewTarget)
        /// The note is to be opened again.
        case open(String, line: NoteLine?)
        /// The note is gone from the vault (deleted or moved from outside): the tab forgot it and goes back to its
        /// list instead of showing the note of another tab.
        case unavailable
    }

    /// Decides what to do when `tab` is chosen; `exists` tells whether a note is in the vault. A note that is not
    /// there is forgotten.
    public mutating func restoration(
        whenChoosing tab: Tab, current: String?, exists: (String) -> Bool
    ) -> Restoration {
        if let view = views[tab] { return .view(view) }
        guard let path = paths[tab] else { return .nothing }
        guard exists(path) else {
            paths[tab] = nil
            lines[tab] = nil
            return .unavailable
        }
        // A line that was waiting is shown even when the note is the open one already.
        if let line = lines.removeValue(forKey: tab) { return .open(path, line: line) }
        return noteToOpen(whenChoosing: tab, current: current).map { .open($0, line: nil) } ?? .nothing
    }

    /// A note (or the folder it lies in) went to the trash: no tab shows it any more.
    public mutating func forget(_ path: String) {
        paths = paths.filter { !VaultPath.isDescendant($0.value, of: path) }
        lines = lines.filter { paths[$0.key] != nil }
    }

    /// Notes were renamed or moved (a folder takes its notes along), or went to the trash: the tabs follow.
    public mutating func apply(_ change: PathChange) {
        for move in change.moves {
            for (tab, path) in paths where VaultPath.isDescendant(path, of: move.from) {
                let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
                paths[tab] = ([move.to] + rest).joined(separator: "/")
            }
        }
        for path in change.removed { forget(path) }
    }
}
