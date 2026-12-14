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

    @Test("the most used come first, the name decides a tie whatever the open tasks")
    func sorting() {
        let rows = TagListing.rows(
            vaultTags: [
                VaultTag(name: "b", noteCount: 2), VaultTag(name: "a", noteCount: 2),
                VaultTag(name: "c", noteCount: 2), VaultTag(name: "top", noteCount: 9),
            ],
            taskTags: [TaskTagCount(name: "c", count: 5)])
        #expect(rows.map(\.name) == ["top", "a", "b", "c"])
    }

    @Test("by name the order is A to Z whatever the counts")
    func sortingByName() {
        let tags = [
            VaultTag(name: "b", noteCount: 9), VaultTag(name: "a", noteCount: 1),
            VaultTag(name: "c", noteCount: 5),
        ]
        let rows = TagListing.rows(vaultTags: tags, taskTags: [], order: .name)
        #expect(rows.map(\.name) == ["a", "b", "c"])
    }

    @Test("by frequency the count is descending and equal counts go by name")
    func sortingByFrequencyWithTies() {
        let tags = [
            VaultTag(name: "b", noteCount: 2), VaultTag(name: "z", noteCount: 7),
            VaultTag(name: "a", noteCount: 2), VaultTag(name: "m", noteCount: 7),
        ]
        let rows = TagListing.rows(vaultTags: tags, taskTags: [], order: .frequency)
        #expect(rows.map(\.name) == ["m", "z", "a", "b"])
    }

    @Test("without any tag the list is empty")
    func empty() {
        #expect(TagListing.rows(vaultTags: [], taskTags: []).isEmpty)
    }

    @Test("accents are kept, nested tags are their own rows, NFD equals NFC")
    func accentsAndNestedTags() {
        let rows = TagListing.rows(
            vaultTags: [
                VaultTag(name: "a", noteCount: 1), VaultTag(name: "a/b", noteCount: 2),
                VaultTag(name: "café", noteCount: 1), VaultTag(name: "cafe", noteCount: 1),
            ],
            taskTags: [
                TaskTagCount(name: "A/B", count: 1), TaskTagCount(name: "cafe\u{0301}", count: 3),
            ])
        #expect(rows.count == 4)
        #expect(rows.first { $0.name == "a/b" }?.openTaskCount == 1)
        #expect(rows.first { $0.name == "a" }?.openTaskCount == 0)
        #expect(rows.first { $0.name == "café" }?.openTaskCount == 3)
        #expect(rows.first { $0.name == "cafe" }?.openTaskCount == 0)
    }
}
