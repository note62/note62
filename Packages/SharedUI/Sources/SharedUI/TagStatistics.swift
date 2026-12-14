import Foundation

/// The numbers about the tags of the vault that the status bar shows while the Tags section is open (docs/09).
/// They come from the same rows as the list of the section (``TagListing``), so the two never disagree.
public struct TagStatistics: Hashable, Sendable {
    /// The tags of the list: the tags of notes and the tags only open tasks have.
    public var tagCount: Int
    /// The notes that have at least one tag (a note counts once, whatever its number of tags).
    public var taggedNoteCount: Int
    /// The tag in most notes. The tags with the same number are decided by the name, so the answer does not change
    /// between two reads. `nil` when no note has a tag (a tag only tasks have is not the most used one).
    public var mostUsed: TagListRow?
    /// The tags that have at least one open or in-progress task.
    public var tagsWithOpenTasks: Int

    public init(tagCount: Int, taggedNoteCount: Int, mostUsed: TagListRow?, tagsWithOpenTasks: Int) {
        self.tagCount = tagCount
        self.taggedNoteCount = taggedNoteCount
        self.mostUsed = mostUsed
        self.tagsWithOpenTasks = tagsWithOpenTasks
    }

    /// Nothing to show: no tag in the vault.
    public var isEmpty: Bool { tagCount == 0 }

    /// Composes the numbers from the rows of the list of tags and the number of the notes with a tag.
    public static func make(rows: [TagListRow], taggedNoteCount: Int) -> TagStatistics {
        let mostUsed = rows.filter { $0.noteCount > 0 }.min { lhs, rhs in
            if lhs.noteCount != rhs.noteCount { return lhs.noteCount > rhs.noteCount }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.name < rhs.name : order == .orderedAscending
        }
        return TagStatistics(
            tagCount: rows.count, taggedNoteCount: taggedNoteCount, mostUsed: mostUsed,
            tagsWithOpenTasks: rows.filter { $0.openTaskCount > 0 }.count)
    }
}

extension VaultSession {
    /// The statistics of the tags of the vault, read from the index off the main thread; `nil` while the index is
    /// not there. The tags of open tasks are those the session keeps while a panel that lists them is on screen
    /// (``taskTagsDidAppear()``).
    public func tagStatistics() async -> TagStatistics? {
        guard let index else { return nil }
        let vaultTags = await vaultTags()
        let taskTags = self.taskTags
        guard let tagged = try? await index.taggedNoteCount() else { return nil }
        return await Task.detached(priority: .utility) {
            TagStatistics.make(
                rows: TagListing.rows(vaultTags: vaultTags, taskTags: taskTags), taggedNoteCount: tagged)
        }.value
    }
}
