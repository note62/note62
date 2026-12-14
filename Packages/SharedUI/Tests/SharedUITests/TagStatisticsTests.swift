import Testing

@testable import SharedUI

@Suite("TagStatistics")
struct TagStatisticsTests {
    @Test("an empty vault has no tags and no most used one")
    func emptyVault() {
        let statistics = TagStatistics.make(rows: [], taggedNoteCount: 0)
        #expect(statistics == TagStatistics(tagCount: 0, taggedNoteCount: 0, mostUsed: nil, tagsWithOpenTasks: 0))
        #expect(statistics.isEmpty)
    }

    @Test("tags with the same number of notes are decided by the name")
    func tieIsDecidedByName() {
        let rows = [
            TagListRow(name: "zahrada", noteCount: 5, openTaskCount: 9),
            TagListRow(name: "dum", noteCount: 5, openTaskCount: 0),
            TagListRow(name: "rodina", noteCount: 2, openTaskCount: 0),
        ]
        #expect(TagStatistics.make(rows: rows, taggedNoteCount: 8).mostUsed?.name == "dum")
        #expect(TagStatistics.make(rows: rows.reversed(), taggedNoteCount: 8).mostUsed?.name == "dum")
    }

    @Test("tags only the tasks have count as tags, but are never the most used one")
    func tagsOnlyInTasks() {
        let rows = [
            TagListRow(name: "work", noteCount: 0, openTaskCount: 3),
            TagListRow(name: "home", noteCount: 0, openTaskCount: 1),
        ]
        let statistics = TagStatistics.make(rows: rows, taggedNoteCount: 0)
        #expect(statistics.tagCount == 2)
        #expect(statistics.tagsWithOpenTasks == 2)
        #expect(statistics.taggedNoteCount == 0)
        #expect(statistics.mostUsed == nil)
        #expect(!statistics.isEmpty)
    }

    @Test("the number of tagged notes is taken as given, not summed over the tags")
    func taggedNotesAreNotSummed() {
        let rows = [
            TagListRow(name: "a", noteCount: 4, openTaskCount: 0),
            TagListRow(name: "b", noteCount: 4, openTaskCount: 2),
        ]
        let statistics = TagStatistics.make(rows: rows, taggedNoteCount: 5)
        #expect(statistics.taggedNoteCount == 5)
        #expect(statistics.tagsWithOpenTasks == 1)
        #expect(statistics.mostUsed == TagListRow(name: "a", noteCount: 4, openTaskCount: 0))
    }
}
