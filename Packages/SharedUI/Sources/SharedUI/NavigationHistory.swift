import Foundation
import VaultKit

/// A view that a tab shows instead of a note.
public enum ViewTarget: Codable, Hashable, Sendable {
    /// A view of tasks (Today, Overdue, a tag…).
    case tasks(TaskViewKind)
    /// A saved view of the vault, by name (NFC).
    case saved(String)
    /// A view that is not saved yet; it does not outlive the session.
    case draft(UUID)
    /// The detail of the habit whose note is at the path (#1052).
    case habit(String)
    /// The page of the journal whose folder is at the path (ADR 0015).
    case journal(String)

    /// The note of the habit this is the detail of, else nil.
    var habitPath: String? {
        if case .habit(let path) = self { path } else { nil }
    }

    /// The folder of the journal this is the page of, else nil.
    var journalPath: String? {
        if case .journal(let path) = self { path } else { nil }
    }

    /// The item of the vault this is a view of, else nil.
    var itemPath: String? { habitPath ?? journalPath }

    /// The same view of the item at another path.
    func moved(to path: String) -> ViewTarget {
        switch self {
        case .habit: .habit(path)
        case .journal: .journal(path)
        case .tasks, .saved, .draft: self
        }
    }
}

/// A place in a note: the note and the 0-based line the caret was on (0 = the top). The place of a tab that
/// shows a view has a `view` and no path.
public struct NoteLocation: Codable, Hashable, Sendable {
    public var path: String
    public var line: Int
    public var view: ViewTarget?
    /// The mode of a journal entry that was opened from the timeline (``VaultSession/entryMode``).
    var entryMode: ViewMode?

    public init(path: String, line: Int = 0, view: ViewTarget? = nil) {
        self.path = path
        self.line = max(0, line)
        self.view = view
    }

    init(view: ViewTarget) {
        self.init(path: "", view: view)
    }
}

/// The back / forward history of one tab (⌘[ and ⌘]): the notes visited in it, with the position in each.
///
/// Visiting a note after going back drops the entries ahead, like a browser does. Visiting the note the tab
/// shows already only updates its position.
public struct NavigationHistory: Codable, Equatable, Sendable {
    public private(set) var entries: [NoteLocation]
    public private(set) var index: Int
    /// The oldest entries fall off after this many.
    public static let limit = 100

    public init() {
        entries = []
        index = -1
    }

    public var current: NoteLocation? { entries.indices.contains(index) ? entries[index] : nil }
    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index >= 0 && index < entries.count - 1 }

    /// The note was opened in this tab (a click in the sidebar, a link, quick open).
    public mutating func visit(_ path: String, line: Int = 0) {
        if let current, current.view == nil, VaultPath.normalized(current.path) == VaultPath.normalized(path) {
            if line > 0 { entries[index].line = line }
            entries[index].entryMode = nil
            return
        }
        entries.removeSubrange((index + 1)...)
        entries.append(NoteLocation(path: path, line: line))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
    }

    /// A view was opened in this tab. Showing the same view only keeps the entry.
    public mutating func visit(view: ViewTarget) {
        if current?.view == view { return }
        entries.removeSubrange((index + 1)...)
        entries.append(NoteLocation(view: view))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
    }

    /// `nil`: the current note is one like any other, in the mode of the window.
    mutating func setEntryMode(_ mode: ViewMode?) {
        guard entries.indices.contains(index), entries[index].view == nil else { return }
        entries[index].entryMode = mode
    }

    /// The view of the current entry is another one now (a new view was saved under a name).
    public mutating func setCurrentView(_ view: ViewTarget) {
        guard entries.indices.contains(index), entries[index].view != nil else { return }
        entries[index].view = view
    }

    /// Every entry that shows `old` shows `new` instead (a saved view that became a draft).
    public mutating func replaceView(_ old: ViewTarget, with new: ViewTarget) {
        entries = entries.map { entry in
            var entry = entry
            if entry.view == old { entry.view = new }
            return entry
        }
    }

    /// A saved view was renamed: the entries that show it show it by its new name.
    public mutating func renameView(_ old: String, to new: String) {
        entries = entries.map { entry in
            var entry = entry
            if case .saved(let name)? = entry.view, name == old { entry.view = .saved(new) }
            return entry
        }
    }

    /// The entries that show `view` are gone from the history (a deleted view that nothing shows any more), except
    /// the current one, which is what the tab shows.
    public mutating func removeView(_ view: ViewTarget) {
        var kept: [NoteLocation] = []
        var newIndex = index
        for (position, entry) in entries.enumerated() {
            if entry.view == view, position != index {
                if position < index { newIndex -= 1 }
            } else {
                kept.append(entry)
            }
        }
        entries = kept
        index = kept.isEmpty ? -1 : max(0, min(newIndex, kept.count - 1))
    }

    /// Every view entry goes, also the current one; the current place becomes the nearest note at or before it.
    mutating func removeViews() {
        var kept: [NoteLocation] = []
        var newIndex = -1
        for (offset, entry) in entries.enumerated() where entry.view == nil {
            kept.append(entry)
            if offset <= index { newIndex = kept.count - 1 }
        }
        entries = kept
        index = kept.isEmpty ? -1 : max(newIndex, 0)
    }

    /// A note was renamed (locked or unlocked): its entries point to the new path.
    public mutating func replacePath(_ old: String, with new: String) {
        let key = VaultPath.normalized(old)
        for position in entries.indices {
            if let view = entries[position].view, let item = view.itemPath {
                if VaultPath.normalized(item) == key { entries[position].view = view.moved(to: new) }
            } else if entries[position].view == nil, VaultPath.normalized(entries[position].path) == key {
                entries[position].path = new
            }
        }
    }

    /// Notes or folders were moved: every entry gets the path `transform` gives for it.
    mutating func remapPaths(_ transform: (String) -> String) {
        for position in entries.indices {
            if let view = entries[position].view, let item = view.itemPath {
                entries[position].view = view.moved(to: transform(item))
            } else if entries[position].view == nil {
                entries[position].path = transform(entries[position].path)
            }
        }
    }

    /// The notes at `path` and below it are gone (the trash): their entries go, and the current entry becomes the
    /// nearest surviving one at or before it. Views are not touched.
    mutating func removeNotes(under path: String) {
        var kept: [NoteLocation] = []
        var newIndex = -1
        for (offset, entry) in entries.enumerated()
        where entry.view != nil || !VaultPath.isDescendant(entry.path, of: path) {
            kept.append(entry)
            if offset <= index { newIndex = kept.count - 1 }
        }
        entries = kept
        index = kept.isEmpty ? -1 : max(newIndex, 0)
    }

    /// Remembers where the caret is in the current note, before the tab leaves it.
    public mutating func updateCurrentLine(_ line: Int) {
        guard entries.indices.contains(index), entries[index].view == nil else { return }
        entries[index].line = max(0, line)
    }

    /// Steps back to the nearest earlier note that `exists`; entries of notes that are gone are skipped.
    @discardableResult
    public mutating func back(exists: (String) -> Bool = { _ in true }) -> NoteLocation? {
        var candidate = index - 1
        while candidate >= 0 {
            if has(entries[candidate], exists) {
                index = candidate
                return entries[candidate]
            }
            candidate -= 1
        }
        return nil
    }

    /// Steps forward to the nearest later note that `exists`.
    @discardableResult
    public mutating func forward(exists: (String) -> Bool = { _ in true }) -> NoteLocation? {
        var candidate = index + 1
        while candidate < entries.count {
            if has(entries[candidate], exists) {
                index = candidate
                return entries[candidate]
            }
            candidate += 1
        }
        return nil
    }

    /// A view is always there (a saved view that is gone shows nothing); a note, the note of a habit and
    /// the folder of a journal have to exist.
    private func has(_ entry: NoteLocation, _ exists: (String) -> Bool) -> Bool {
        if let item = entry.view?.itemPath { return exists(item) }
        return entry.view != nil || exists(entry.path)
    }

    /// Whether a restored entry stays: a view that was not saved is gone with its session.
    private static func keeps(_ entry: NoteLocation, _ exists: (String) -> Bool) -> Bool {
        switch entry.view {
        case .draft: false
        case .habit(let path), .journal(let path): exists(path)
        case .some: true
        case nil: exists(entry.path)
        }
    }

    /// Whether `back(exists:)` would find a note.
    public func canGoBack(exists: (String) -> Bool) -> Bool {
        guard index > 0 else { return false }
        return entries[..<index].contains { has($0, exists) }
    }

    /// Whether `forward(exists:)` would find a note.
    public func canGoForward(exists: (String) -> Bool) -> Bool {
        guard index >= 0, index < entries.count - 1 else { return false }
        return entries[(index + 1)...].contains { has($0, exists) }
    }

    /// Drops the entries of notes that do not exist (restoring after a start); the current entry becomes the
    /// nearest surviving one at or before it.
    mutating func prune(exists: (String) -> Bool) {
        var kept: [NoteLocation] = []
        var newIndex = -1
        for (offset, entry) in entries.enumerated() where Self.keeps(entry, exists) {
            kept.append(entry)
            if offset <= index { newIndex = kept.count - 1 }
        }
        entries = kept
        index = kept.isEmpty ? -1 : max(newIndex, 0)
    }
}

/// One tab of the window: its own navigation history. A tab without entries is a new, empty tab.
public struct NoteTab: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var history: NavigationHistory
    /// The temporary tab (docs/09): a plain opening replaces what it shows. A window has at most one.
    public var isTemporary: Bool

    public init(id: UUID = UUID(), history: NavigationHistory = NavigationHistory(), isTemporary: Bool = false) {
        self.id = id
        self.history = history
        self.isTemporary = isTemporary
    }

    /// A tab saved by an older version is a permanent one.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        history = try values.decode(NavigationHistory.self, forKey: .history)
        isTemporary = try values.decodeIfPresent(Bool.self, forKey: .isTemporary) ?? false
    }

    /// The note the tab shows (`nil` for an empty tab).
    public var path: String? {
        guard let current = history.current, current.view == nil else { return nil }
        return current.path
    }

    /// The view the tab shows (`nil` for a note or an empty tab).
    public var view: ViewTarget? { history.current?.view }
}
