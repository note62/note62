import Foundation
import VaultKit

/// The selection of the tree of the vault (docs/09, "Soubory"): one item or several, as in the Finder. This is the
/// state and the rules only; the window passes the visible order of the rows, and the actions on the selection are
/// in `VaultSession+BulkItems.swift`.
public struct TreeSelection: Equatable, Sendable {
    /// The selected paths.
    public private(set) var paths: Set<String>
    /// Where a range (⇧) starts: the item that was last chosen without ⇧.
    public private(set) var anchor: String?
    /// The item the keyboard works from: the last one chosen, or the end of the range. The session keeps it equal
    /// to `VaultSession.selection`.
    public private(set) var cursor: String?

    public init() {
        paths = []
    }

    public init(single path: String?) {
        paths = path.map { [$0] } ?? []
        anchor = path
        cursor = path
    }

    public init(paths: Set<String>, cursor: String?) {
        self.paths = paths
        anchor = cursor
        self.cursor = cursor
    }

    public var isEmpty: Bool { paths.isEmpty }

    public func contains(_ path: String) -> Bool { paths.contains(path) }

    /// A click without a modifier: this item and nothing else.
    public mutating func select(_ path: String?) {
        self = TreeSelection(single: path)
    }

    /// ⌘-click: the item joins the selection, or leaves it when it is in.
    public mutating func toggle(_ path: String) {
        if paths.contains(path) { paths.remove(path) } else { paths.insert(path) }
        anchor = path
        cursor = path
    }

    /// ⇧-click: everything between the anchor and `path`, in the order of `visible` (the rows on screen). When the
    /// anchor is not on screen the range starts at the cursor, and without that the item is the only one.
    public mutating func extend(to path: String, visible: [String]) {
        guard let end = visible.firstIndex(of: path) else { return }
        let start =
            [anchor, cursor].compactMap { $0 }.compactMap { name in visible.firstIndex(of: name) }.first ?? end
        anchor = visible[start]
        paths = Set(visible[min(start, end)...max(start, end)])
        cursor = path
    }

    /// ⇧ with an arrow: the range grows or shrinks by one row from the cursor.
    public mutating func extend(by step: Int, visible: [String]) {
        guard !visible.isEmpty else { return }
        let current = cursor.flatMap { visible.firstIndex(of: $0) } ?? (step > 0 ? -1 : visible.count)
        extend(to: visible[min(max(current + step, 0), visible.count - 1)], visible: visible)
    }

    /// Esc.
    public mutating func clear() {
        self = TreeSelection()
    }

    /// The items were renamed or moved: the selection follows.
    public mutating func remap(_ transform: (String) -> String) {
        paths = Set(paths.map(transform))
        anchor = anchor.map(transform)
        cursor = cursor.map(transform)
    }

    /// Items that are not in the vault any more drop out.
    public mutating func prune(keeping exists: (String) -> Bool) {
        paths = paths.filter(exists)
        if let anchor, !exists(anchor) { self.anchor = nil }
        if let cursor, !exists(cursor) { self.cursor = nil }
    }

    /// The item and everything below it drop out (it went to the trash).
    public mutating func remove(under path: String) {
        let below = { (other: String) in VaultPath.isDescendant(other, of: path) }
        paths = paths.filter { !below($0) }
        if let anchor, below(anchor) { self.anchor = nil }
        if let cursor, below(cursor) { self.cursor = nil }
    }

    /// The paths an action works on: a folder and something inside it count as the folder alone. The order is the
    /// order of `ordered` (the visible rows); paths that are not in it follow, sorted.
    public static func topLevel(_ paths: some Collection<String>, ordered: [String] = []) -> [String] {
        let wanted = Set(paths)
        let rank = Dictionary(ordered.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let sorted = wanted.sorted { left, right in
            switch (rank[left], rank[right]) {
            case (let a?, let b?): a < b
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): left < right
            }
        }
        return sorted.filter { path in
            !wanted.contains { $0 != path && VaultPath.isDescendant(path, of: $0) }
        }
    }
}
