import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct QuickTaskTargetTests {
    @Test func choiceIsRememberedAndDefaultsToToday() {
        let scratch = TestDefaults("QuickTaskTargetTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(QuickTaskTarget.stored(defaults) == .today)
        QuickTaskTarget.inbox.store(defaults)
        #expect(QuickTaskTarget.stored(defaults) == .inbox)
        defaults.set("nonsense", forKey: QuickTaskTarget.storageKey)
        #expect(QuickTaskTarget.stored(defaults) == .today)
    }

    @Test func dueLabelFollowsTheLocale() {
        let due = TaskDue(date: TaskDate(year: 2026, month: 12, day: 18)!)
        let czech = QuickTaskFormat.dueLabel(due, locale: Locale(identifier: "cs_CZ"))
        #expect(czech.contains("pá") && czech.contains("18") && czech.contains("12"))
        let english = QuickTaskFormat.dueLabel(due, locale: Locale(identifier: "en_US"))
        #expect(english.contains("Fri") && english.contains("12/18"))
        let timed = TaskDue(date: due.date, time: TaskTime(hour: 9, minute: 5))
        #expect(QuickTaskFormat.dueLabel(timed, locale: Locale(identifier: "cs_CZ")).hasSuffix("09:05"))
    }

    @Test func onlyMarkdownIsALastNote() {
        #expect(QuickTaskTarget.isMarkdown("Notes/A.md") && QuickTaskTarget.isMarkdown("A.MARKDOWN"))
        #expect(!QuickTaskTarget.isMarkdown("Diagrams/flow.mmd") && !QuickTaskTarget.isMarkdown("data.csv"))
    }

    @Test func noteNameIsTheFileNameWithoutExtension() {
        #expect(QuickTaskFormat.noteName("Journal/2026-12-18.md") == "2026-12-18")
    }

    @Test func tasksGoToTheChosenNote() async throws {
        let folder = try TempFolder()
        try folder.write("Notes/Open.md", "# Open\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let inbox = try await session.captureTask("Buy milk", to: .inbox)
        #expect(inbox == "Inbox/Tasks.md")
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent(inbox), encoding: .utf8).hasSuffix(
                "- [ ] Buy milk\n"))
        // No note open: the last note falls back to today's note.
        let fallback = try await session.captureTask("Call Anna", to: .lastNote)
        #expect(fallback.hasPrefix("Journal/"))
        let today = try await session.captureTask("Pay rent", to: .today)
        #expect(today == fallback)
    }

    @Test func modelAddsAndReportsTheNote() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session, target: .capture)
        let result = await model.addTask("Pay rent !!", to: .inbox)
        #expect(result == .success("Inbox/Tasks.md"))
        #expect(await model.addTask("  ", to: .inbox) == .failure(.empty))
        model.close()
    }

    @Test func aTaskBeingWrittenIsNotAddedTwice() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session, target: .capture)
        // The window was closed and opened again while the line was written, and Return was pressed again.
        async let first = model.addTask("Pay rent", to: .inbox)
        async let second = model.addTask("Pay rent", to: .inbox)
        let results = await [first, second]
        #expect(results.filter { $0 == .success("Inbox/Tasks.md") }.count == 1)
        #expect(results.contains(.failure(.empty)))
        let text = try String(contentsOf: folder.url.appendingPathComponent("Inbox/Tasks.md"), encoding: .utf8)
        #expect(text.components(separatedBy: "Pay rent").count == 2)
        // Once it is written, the same line can be added again.
        #expect(await model.addTask("Pay rent", to: .inbox) == .success("Inbox/Tasks.md"))
        model.close()
    }
}
