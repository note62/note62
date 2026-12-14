import Foundation
import TasksKit

/// A row of the list of tags: a tag of the vault with the number of notes and the number of open tasks that have it.
public struct TagListRow: Identifiable, Hashable, Sendable {
    public var name: String
    public var noteCount: Int
    public var openTaskCount: Int
    public var id: String { TagKey.of(name) }

    public init(name: String, noteCount: Int, openTaskCount: Int) {
        self.name = name
        self.noteCount = noteCount
        self.openTaskCount = openTaskCount
    }
}

/// The order of the list of tags (docs/09), kept in the settings of the left panel.
public enum TagSortOrder: String, CaseIterable, Sendable {
    /// By the name, A to Z.
    case name
    /// By the number of notes with the tag, the most used first, tags with the same number by name.
    case frequency
}

/// The list of the tags of the left panel (docs/09): the tags of the notes and the tags of the open tasks in one list.
public enum TagListing {
    /// Merges the tags of the notes with the tags of the open tasks. Names are compared by `TagKey` (the
    /// spelling of the tag of the notes wins, a tag only the tasks have keeps their spelling). The rows come in
    /// the given order, by default the most used first.
    public static func rows(
        vaultTags: [VaultTag], taskTags: [TaskTagCount], order: TagSortOrder = .frequency
    ) -> [TagListRow] {
        var merged: [String: TagListRow] = [:]
        for tag in vaultTags {
            let key = TagKey.of(tag.name)
            var row = merged[key] ?? TagListRow(name: tag.name, noteCount: 0, openTaskCount: 0)
            row.noteCount += tag.noteCount
            merged[key] = row
        }
        for tag in taskTags {
            let key = TagKey.of(tag.name)
            var row = merged[key] ?? TagListRow(name: tag.name, noteCount: 0, openTaskCount: 0)
            row.openTaskCount += tag.count
            merged[key] = row
        }
        return sorted(Array(merged.values), by: order)
    }

    /// Sorts the rows: by name (A to Z, digits by value, the same names by code points) or by the number of notes
    /// (descending) with the name deciding a tie.
    public static func sorted(_ rows: [TagListRow], by order: TagSortOrder) -> [TagListRow] {
        rows.sorted {
            if order == .frequency, $0.noteCount != $1.noteCount { return $0.noteCount > $1.noteCount }
            let result = $0.name.localizedStandardCompare($1.name)
            return result == .orderedSame ? $0.name < $1.name : result == .orderedAscending
        }
    }
}
