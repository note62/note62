import Testing

@testable import SharedUI

@Suite("TagListing")
struct TagListingTests {
    @Test("tags of notes and tasks with the same name in any case are one row")
    func mergesNamesWithoutRegardToCase() {
        let rows = TagListing.rows(
            vaultTags: [VaultTag(name: "Home", noteCount: 3)],
            taskTags: [TaskTagCount(name: "home", count: 2)])
        #expect(rows == [TagListRow(name: "Home", noteCount: 3, openTaskCount: 2)])
    }

    @Test("a tag without open tasks has none, a tag only tasks have has no notes")
    func countsOfOneSideAreZero() {
        let rows = TagListing.rows(
            vaultTags: [VaultTag(name: "garden", noteCount: 4)],
            taskTags: [TaskTagCount(name: "work", count: 1)])
        #expect(
            rows == [
                TagListRow(name: "garden", noteCount: 4, openTaskCount: 0),
                TagListRow(name: "work", noteCount: 0, openTaskCount: 1),
            ])
    }

    @Test("the most used come first, then open tasks, then the name")
    func sorting() {
        let rows = TagListing.rows(
            vaultTags: [
                VaultTag(name: "b", noteCount: 2), VaultTag(name: "a", noteCount: 2),
                VaultTag(name: "c", noteCount: 2), VaultTag(name: "top", noteCount: 9),
            ],
            taskTags: [TaskTagCount(name: "c", count: 5)])
        #expect(rows.map(\.name) == ["top", "c", "a", "b"])
    }

    @Test("without any tag the list is empty")
    func empty() {
        #expect(TagListing.rows(vaultTags: [], taskTags: []).isEmpty)
    }
}
