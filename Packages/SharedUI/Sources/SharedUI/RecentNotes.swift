import Foundation
import IndexKit
import Observation

// "Recent" (docs/09, #1335): the notes edited last, for the column of the Mac and of the iPad.

/// The rows of one column. While the pointer is on the list, or a finger on it, the rows stay where they are, so
/// that the row being clicked does not move away; what was read meanwhile is shown afterwards.
@MainActor @Observable public final class RecentNotesList {
    /// `nil` until the index has answered.
    public private(set) var rows: [RecentlyEditedNote]?
    private var latest: [RecentlyEditedNote]?
    private var isHeld = false

    public init() {}

    public func update(_ found: [RecentlyEditedNote]?) {
        latest = found
        // Nothing on screen: nothing can move.
        if !isHeld || rows?.isEmpty != false { rows = found }
    }

    public func hold(_ held: Bool) {
        isHeld = held
        if !held { rows = latest }
    }

    /// The time of the edit as a row shows it: "Today at 14:32", "Yesterday at 9:00", otherwise the date.
    public static func timeText(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

extension VaultSession {
    /// How many notes "Recent" shows.
    public static let recentlyEditedLimit = 15

    /// The notes edited last as the index knows them, more than are shown: the tree may leave some out. `nil` while
    /// there is no index.
    public func recentlyEditedNotes() async -> [RecentlyEditedNote]? {
        guard let index else { return nil }
        return try? await index.recentlyEdited(limit: Self.recentlyEditedLimit * 2)
    }

    /// The rows to show: what the tree has as a note now (a renamed or deleted one is left out until the index
    /// follows), at most ``recentlyEditedLimit``.
    public func shownRecentNotes(_ rows: [RecentlyEditedNote]) -> [RecentlyEditedNote] {
        Array(rows.lazy.filter { self.root.item(at: $0.path)?.kind == .note }.prefix(Self.recentlyEditedLimit))
    }
}
