import Foundation
import Testing

@testable import SharedUI

@Suite struct HistoryDiffTests {
    private func lines(_ count: Int, prefix: String = "line") -> String {
        (1...count).map { "\(prefix) \($0)" }.joined(separator: "\n") + "\n"
    }

    @Test func equalTextsHaveNoDifference() {
        #expect(HistoryDiff.rows(old: "a\nb\n", new: "a\nb\n") == nil)
    }

    @Test func removedAndAddedLinesAreMarked() throws {
        let rows = try #require(HistoryDiff.rows(old: "a\nold\nc\n", new: "a\nnew\nc\n"))
        let contents = rows.map(\.content)
        #expect(contents.contains(.line(.removed, "old")))
        #expect(contents.contains(.line(.added, "new")))
    }

    @Test func longUnchangedRunsAreFolded() throws {
        let old = lines(40)
        let new = old.replacingOccurrences(of: "line 20\n", with: "changed\n")
        let rows = try #require(HistoryDiff.rows(old: old, new: new, context: 2))
        // 2 lines of context on each side of the change, the rest is folded into two runs.
        let folded = rows.compactMap { row -> Int? in
            if case .skipped(let count) = row.content { count } else { nil }
        }
        #expect(folded == [17, 18])
        #expect(rows.count == 2 + 2 + 2 + 1 + 1 + 0)
    }

    @Test func contextNearTheEdgesIsNotFolded() throws {
        let rows = try #require(HistoryDiff.rows(old: "a\nb\n", new: "a\nb\nc\n"))
        #expect(rows.allSatisfy { if case .skipped = $0.content { false } else { true } })
        #expect(rows.last?.content == .line(.added, "c"))
    }

    @Test func rowIdsAreUnique() throws {
        let rows = try #require(HistoryDiff.rows(old: lines(30), new: lines(30, prefix: "other")))
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func finalLineBreakAloneIsADifference() throws {
        let added = try #require(HistoryDiff.rows(old: "hello", new: "hello\n"))
        #expect(added.map(\.content) == [.versionLacksFinalBreak])
        let removed = try #require(HistoryDiff.rows(old: "hello\n", new: "hello"))
        #expect(removed.map(\.content) == [.noteLacksFinalBreak])
    }

    @Test func finalLineBreakComesAfterChangedLines() throws {
        let rows = try #require(HistoryDiff.rows(old: "a\nb", new: "a\nc\n"))
        #expect(rows.last?.content == .versionLacksFinalBreak)
        #expect(rows.map(\.content).contains(.line(.added, "c")))
    }

    @Test func bigTextsAreNotComparedEvenOnOneLine() {
        #expect(HistoryDiff.isTooLong(String(repeating: "x", count: HistoryDiff.maxBytes + 1)))
        #expect(!HistoryDiff.isTooLong(String(repeating: "x", count: 1_000)))
    }

    @Test func tooLongTextsAreRecognized() {
        #expect(!HistoryDiff.isTooLong("a\nb\n"))
        #expect(HistoryDiff.isTooLong(String(repeating: "x\n", count: HistoryDiff.maxLines + 1)))
    }
}
