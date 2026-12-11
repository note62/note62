import Foundation
import VaultKit

/// A place in a note: the note and the 0-based line the caret was on (0 = the top).
public struct NoteLocation: Codable, Hashable, Sendable {
    public var path: String
    public var line: Int

    public init(path: String, line: Int = 0) {
        self.path = path
        self.line = max(0, line)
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
        if let current, VaultPath.normalized(current.path) == VaultPath.normalized(path) {
            if line > 0 { entries[index].line = line }
            return
        }
        entries.removeSubrange((index + 1)...)
        entries.append(NoteLocation(path: path, line: line))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
    }

    /// A note was renamed (locked or unlocked): its entries point to the new path.
    public mutating func replacePath(_ old: String, with new: String) {
        let key = VaultPath.normalized(old)
        for position in entries.indices where VaultPath.normalized(entries[position].path) == key {
            entries[position].path = new
        }
    }

    /// Notes or folders were moved: every entry gets the path `transform` gives for it.
    mutating func remapPaths(_ transform: (String) -> String) {
        for position in entries.indices { entries[position].path = transform(entries[position].path) }
    }

    /// Remembers where the caret is in the current note, before the tab leaves it.
    public mutating func updateCurrentLine(_ line: Int) {
        guard entries.indices.contains(index) else { return }
        entries[index].line = max(0, line)
    }

    /// Steps back to the nearest earlier note that `exists`; entries of notes that are gone are skipped.
    @discardableResult
    public mutating func back(exists: (String) -> Bool = { _ in true }) -> NoteLocation? {
        var candidate = index - 1
        while candidate >= 0 {
            if exists(entries[candidate].path) {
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
            if exists(entries[candidate].path) {
                index = candidate
                return entries[candidate]
            }
            candidate += 1
        }
        return nil
    }

    /// Whether `back(exists:)` would find a note.
    public func canGoBack(exists: (String) -> Bool) -> Bool {
        guard index > 0 else { return false }
        return entries[..<index].contains { exists($0.path) }
    }

    /// Whether `forward(exists:)` would find a note.
    public func canGoForward(exists: (String) -> Bool) -> Bool {
        guard index >= 0, index < entries.count - 1 else { return false }
        return entries[(index + 1)...].contains { exists($0.path) }
    }

    /// Drops the entries of notes that do not exist (restoring after a start); the current entry becomes the
    /// nearest surviving one at or before it.
    mutating func prune(exists: (String) -> Bool) {
        var kept: [NoteLocation] = []
        var newIndex = -1
        for (offset, entry) in entries.enumerated() where exists(entry.path) {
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

    public init(id: UUID = UUID(), history: NavigationHistory = NavigationHistory()) {
        self.id = id
        self.history = history
    }

    /// The note the tab shows (`nil` for an empty tab).
    public var path: String? { history.current?.path }
}
