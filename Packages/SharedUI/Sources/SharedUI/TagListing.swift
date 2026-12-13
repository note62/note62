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

/// The list of the tags of the left panel (docs/09): the tags of the notes and the tags of the open tasks in one list.
public enum TagListing {
    /// Merges the tags of the notes with the tags of the open tasks. Names are compared by `TagKey` (the
    /// spelling of the tag of the notes wins, a tag only the tasks have keeps their spelling). The most used tags
    /// come first (notes, then open tasks), tags with the same numbers by name.
    public static func rows(vaultTags: [VaultTag], taskTags: [TaskTagCount]) -> [TagListRow] {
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
        return merged.values.sorted {
            if $0.noteCount != $1.noteCount { return $0.noteCount > $1.noteCount }
            if $0.openTaskCount != $1.openTaskCount { return $0.openTaskCount > $1.openTaskCount }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }
}
