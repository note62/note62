import Foundation
import VaultKit

/// Which note belongs to which tab of the phone. The vault has one open note, but every tab keeps its own
/// content: a tab that shows a note remembers it, and when the tab is chosen again that note is opened again.
public struct NoteTabMemory<Tab: Hashable & Sendable>: Sendable {
    private var paths: [Tab: String] = [:]

    public init() {}

    /// The tab shows `path` (a note was opened in it), or no note any more (`nil`: it is back at a list).
    public mutating func record(_ path: String?, for tab: Tab) {
        paths[tab] = path
    }

    /// The note the tab shows, if any.
    public func path(for tab: Tab) -> String? { paths[tab] }

    /// The note to open when `tab` is chosen: its own, unless that one is the open note already.
    public func noteToOpen(whenChoosing tab: Tab, current: String?) -> String? {
        guard let path = paths[tab] else { return nil }
        if let current, VaultPath.normalized(current) == VaultPath.normalized(path) { return nil }
        return path
    }

    /// A note (or the folder it lies in) went to the trash: no tab shows it any more.
    public mutating func forget(_ path: String) {
        paths = paths.filter { !VaultPath.isDescendant($0.value, of: path) }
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
