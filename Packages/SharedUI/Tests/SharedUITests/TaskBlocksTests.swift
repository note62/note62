import EditorKit
import Foundation
import PreviewKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct TaskBlocksTests {
    private func day(_ offset: Int) throws -> TaskDate {
        let today = try #require(TaskDate(Date(), in: .current))
        return try #require(today.adding(days: offset))
    }

    @Test func aBlockShowsTheTasksOfItsQuery() async throws {
        let folder = try TempFolder()
        let today = try day(0)
        let yesterday = try day(-1)
        try folder.write(
            "Projects/Kolo.md",
            """
            - [ ] Promazat řetěz @\(yesterday) !! every week #kolo
            - [ ] Dnešní @\(today) #kolo
            - [ ] Jiný tag @\(today) #auto
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let note =
            "# Úkoly\n\n```tasks\nview: today\n```\n\n```tasks\nview: tag\ntag: kolo\n```\n\n```tasks\nview: nope\n```\n"
        let views = await session.taskBlockViews(in: note)
        #expect(views.count == 3)

        let todayView = try #require(views[PreviewTaskView.key(forBlock: "view: today")])
        #expect(todayView.items.map(\.text) == ["Promazat řetěz", "Dnešní", "Jiný tag"])
        #expect(todayView.items.map(\.group) == ["Overdue", "Today", "Today"])
        let first = try #require(todayView.items.first)
        #expect(first.path == "Projects/Kolo.md" && first.line == 0 && first.note == "Kolo")
        #expect(
            first.isOverdue && first.priority == 2
                && first.repeatText == RecurrenceLabel.text(for: .interval(count: 1, unit: .week)))
        #expect(first.due == "\(yesterday)" && first.source.hasPrefix("- [ ] Promazat"))

        let tagView = try #require(views[PreviewTaskView.key(forBlock: "view: tag\ntag: kolo")])
        #expect(tagView.items.map(\.text) == ["Promazat řetěz", "Dnešní"])

        let broken = try #require(views[PreviewTaskView.key(forBlock: "view: nope")])
        #expect(broken.error != nil && broken.items.isEmpty)
    }

    @Test func aQueryErrorIsShownInTheLanguageOfTheApp() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.taskTexts.queryError = { kind in
            if case .invalidValue(let key) = kind { return "neplatná hodnota klíče `\(key)`" }
            return "jiná chyba"
        }
        let views = await session.taskBlockViews(in: "```tasks\nview: nope\n```\n")
        let broken = try #require(views[PreviewTaskView.key(forBlock: "view: nope")])
        #expect(broken.error == "1:7: neplatná hodnota klíče `view`")
    }

    @Test func noBlockMeansNoWork() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await session.taskBlockViews(in: "# Nic\n").isEmpty)
    }

    @Test func blockKeysAgreeWithCRLFAndAnUnclosedBlock() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] a @\(try day(0))\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let views = await session.taskBlockViews(in: "x\r\n```tasks\r\nview: today\r\n```\r\n```tasks\r\nview: overdue")
        #expect(Set(views.keys) == [PreviewTaskView.key(forBlock: "view: today"), "view: overdue"])
    }

    @Test func togglingATaskOfAnotherNoteWritesTheFile() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "text\n- [ ] Zavolat @2026-12-11\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let changed = try session.toggleTask(
            inNote: "B.md", line: .disk(DiskLine(1)), source: "- [ ] Zavolat @2026-12-11")
        #expect(changed)
        let today = try day(0)
        #expect(try session.vault.readNote(at: "B.md") == "text\n- [x] Zavolat @2026-12-11 done:\(today)\n")
        // and back
        #expect(
            try session.toggleTask(
                inNote: "B.md", line: .disk(DiskLine(1)), source: "- [x] Zavolat @2026-12-11 done:\(today)"))
        #expect(try session.vault.readNote(at: "B.md") == "text\n- [ ] Zavolat @2026-12-11\n")
    }

    @Test func aRecurringTaskGetsItsNextOccurrence() async throws {
        let folder = try TempFolder()
        let today = try day(0)
        let next = try day(7)
        try folder.write("R.md", "- [ ] Zalít @\(today) every week\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(
            try session.toggleTask(inNote: "R.md", line: .disk(DiskLine(0)), source: "- [ ] Zalít @\(today) every week")
        )
        #expect(
            try session.vault.readNote(at: "R.md")
                == "- [ ] Zalít @\(next) every week\n- [x] Zalít @\(today) every week done:\(today)\n")
    }

    @Test func aStaleViewIsRefusedAndNothingIsWritten() async throws {
        let folder = try TempFolder()
        try folder.write("S.md", "- [ ] Jiný text\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(throws: (any Error).self) {
            try session.toggleTask(inNote: "S.md", line: .disk(DiskLine(0)), source: "- [ ] Zavolat @2026-12-11")
        }
        #expect(try session.vault.readNote(at: "S.md") == "- [ ] Jiný text\n")
    }

    @Test func aMovedLineIsFoundAgainByItsText() async throws {
        let folder = try TempFolder()
        try folder.write("M.md", "nový řádek\n- [ ] Zavolat\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // the view saw the task on line 0, a line was added above it since
        #expect(try session.toggleTask(inNote: "M.md", line: .disk(DiskLine(0)), source: "- [ ] Zavolat"))
        #expect(try session.vault.readNote(at: "M.md").contains("- [x] Zavolat done:"))
    }
}
