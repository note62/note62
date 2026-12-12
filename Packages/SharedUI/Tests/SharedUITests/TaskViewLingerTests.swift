import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// A scheduler the test drives: nothing happens until `fire` is called.
@MainActor
private final class ManualScheduler {
    struct Timer {
        var delay: TimeInterval
        var action: @MainActor () -> Void
        var cancelled = false
    }
    var timers: [Timer] = []

    var scheduler: TaskRemovalScheduler {
        { [self] delay, action in
            timers.append(Timer(delay: delay, action: action))
            let index = timers.count - 1
            return { [self] in timers[index].cancelled = true }
        }
    }

    func fire(_ index: Int) {
        guard !timers[index].cancelled else { return }
        timers[index].action()
    }
}

@MainActor
private func today() throws -> TaskDate { try #require(TaskDate(Date(), in: .current)) }

@MainActor
private func names(_ model: TaskViewModel) -> [String] { model.sections.flatMap(\.rows).map(\.task.text) }

@MainActor
private func states(_ model: TaskViewModel) -> [TaskState] { model.sections.flatMap(\.rows).map(\.task.state) }

/// Evaluates the view until the index shows the change (`condition`).
@MainActor
private func settle(_ model: TaskViewModel, until condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        await model.reload()
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}

@MainActor
@Suite struct TaskViewLingerTests {
    /// The folder lives as long as the session (it is removed when it is released).
    private struct Fixture {
        var folder: TempFolder
        var session: VaultSession
        var model: TaskViewModel
        var manual: ManualScheduler
    }

    private func setUp(_ text: String) async throws -> Fixture {
        let folder = try TempFolder()
        try folder.write("A.md", text)
        let session = try await makeIndexedSession(folder)
        let model = session.showTaskView(.today)
        let manual = ManualScheduler()
        model.scheduler = manual.scheduler
        await model.reload()
        return Fixture(folder: folder, session: session, model: model, manual: manual)
    }

    @Test func aCompletedTaskStaysDoneAndWritesAtOnce() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] two @\(day)\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(try session.vault.readNote(at: "A.md").hasPrefix("- [x] one @\(day) done:\(day)\n"))
        #expect(manual.timers.map(\.delay) == [TaskViewModel.lingerDelay])
        #expect(names(model) == ["one", "two"] && states(model) == [.done, .open])
        #expect(model.hasPendingRemovals)
        // Whenever the index catches up, the row stays.
        #expect(await settle(model) { names(model) == ["one", "two"] && states(model) == [.done, .open] })
        try? await Task.sleep(for: .milliseconds(300))
        await model.reload()
        #expect(names(model) == ["one", "two"] && states(model) == [.done, .open])
        // The time is up.
        manual.fire(0)
        #expect(names(model) == ["two"] && !model.hasPendingRemovals)
    }

    @Test func aTaskReopenedElsewhereStaysAfterTheTimeIsUp() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] two @\(day)\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        // Another editor (or the sync) reopens it during the lingering.
        try fixture.folder.write("A.md", "- [ ] one @\(day)\n- [ ] two @\(day)\n")
        manual.fire(0)
        #expect(await settle(model) { names(model) == ["one", "two"] && states(model) == [.open, .open] })
        try? await Task.sleep(for: .milliseconds(300))
        await model.reload()
        #expect(names(model) == ["one", "two"] && states(model) == [.open, .open])
    }

    @Test func aCompletedTaskOfAProjectStaysInItsOwnSectionInTheViewByArea() async throws {
        let folder = try TempFolder()
        defer { withExtendedLifetime(folder) {} }
        try folder.write("Areas/Work/a.md", "- [ ] work\n")
        try folder.write("Projects/Site/c.md", "- [ ] site\n- [ ] more\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try session.vault.applyParaTemplate(names: .english)
        let model = TaskViewModel(session: session, kind: .byArea)
        model.grouping = .area
        let manual = ManualScheduler()
        model.scheduler = manual.scheduler
        #expect(await settle(model) { model.count == 3 })
        func site() -> TaskViewSection? { model.sections.first { $0.bucket?.key == .project("Site") } }
        model.toggle(try #require(site()?.rows.first { $0.task.text == "site" }))
        // The index follows the file: the held row is not in what it reports any more.
        let note = "Projects/Site/c.md"
        #expect(await settle(model) { (try? session.vault.readNote(at: note).contains("[x] site")) == true })
        try? await Task.sleep(for: .milliseconds(300))
        await model.reload()
        #expect(site()?.rows.map(\.task.text) == ["site", "more"])
        #expect(site()?.rows.first?.task.state == .done)
        #expect(!model.sections.contains { $0.bucket?.parent == nil && $0.rows.contains { $0.task.text == "site" } })
    }

    @Test func flushingKeepsATaskReopenedElsewhere() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] two @\(day)\n")
        let (session, model) = (fixture.session, fixture.model)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        try fixture.folder.write("A.md", "- [ ] one @\(day)\n- [ ] two @\(day)\n")
        model.flushPendingRemovals()
        #expect(await settle(model) { names(model) == ["one", "two"] })
        try? await Task.sleep(for: .milliseconds(300))
        await model.reload()
        #expect(names(model) == ["one", "two"] && states(model) == [.open, .open])
    }

    @Test func aSecondClickBringsTheTaskBack() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] two @\(day)\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(model.failure == nil)
        #expect(try session.vault.readNote(at: "A.md") == "- [ ] one @\(day)\n- [ ] two @\(day)\n")
        #expect(manual.timers[0].cancelled)
        manual.fire(0)
        #expect(names(model) == ["one", "two"] && states(model) == [.open, .open])
        // It stays after the index follows, and can be completed again.
        #expect(await settle(model) { names(model) == ["one", "two"] && !model.hasPendingRemovals })
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(states(model) == [.done, .open])
        #expect(manual.timers.count == 2)
    }

    @Test func losingFocusFlushesThePendingRemovals() async throws {
        let day = try today()
        let fixture = try await setUp(
            "- [ ] one @\(day)\n- [ ] two @\(day)\n- [ ] three @\(day)\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows[0]))
        model.toggle(try #require(model.sections.first?.rows[2]))
        #expect(states(model) == [.done, .open, .done])
        model.flushPendingRemovals()
        #expect(names(model) == ["two"] && !model.hasPendingRemovals)
        #expect(manual.timers.allSatisfy { $0.cancelled })
    }

    @Test func switchingTheViewDropsThePendingRemovals() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] later\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        model.select(.noDate)
        #expect(!model.hasPendingRemovals && manual.timers[0].cancelled)
        #expect(await settle(model) { names(model) == ["later"] })
    }

    @Test func aRepeatingTaskLeavesAtOnce() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] water @\(day) every week\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(manual.timers.isEmpty && !model.hasPendingRemovals)
    }

    @Test func undoRestoresTheStateBeforeTheClick() async throws {
        let folder = try TempFolder()
        defer { withExtendedLifetime(folder) {} }
        let day = try today()
        try folder.write("A.md", "- [@] one @\(day)\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = session.showTaskView(.inProgress)
        let manual = ManualScheduler()
        model.scheduler = manual.scheduler
        await model.reload()
        model.toggle(try #require(model.sections.first?.rows.first))
        model.toggle(try #require(model.sections.first?.rows.first))
        #expect(try session.vault.readNote(at: "A.md") == "- [@] one @\(day)\n")
        #expect(states(model) == [.inProgress])
        // The index catches up and the reverted entry is dropped (it is not held until the focus is lost).
        #expect(await settle(model) { !model.hasLingeringRows && states(model) == [.inProgress] })
    }

    @Test func filtersApplyToTheHeldRows() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day) #a\n- [ ] two @\(day) #b\n")
        let (session, model) = (fixture.session, fixture.model)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows.first))
        model.tagFilter = "b"
        #expect(names(model) == ["two"])
        model.tagFilter = nil
        #expect(names(model) == ["one", "two"])
    }

    @Test func anEditAfterTheCompletionDropsTheHeldRow() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] one @\(day)\n- [ ] two @\(day)\n")
        let (session, model, manual) = (fixture.session, fixture.model, fixture.manual)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        let row = try #require(model.sections.first?.rows.first)
        model.toggle(row)
        model.setPriority(.high, of: try #require(model.sections.first?.rows.first))
        #expect(model.failure == nil)
        #expect(manual.timers[0].cancelled && !model.hasPendingRemovals)
        let first = try #require(try session.vault.readNote(at: "A.md").split(separator: "\n").first)
        #expect(first.hasPrefix("- [x] one") && first.contains("!!!") && first.contains("done:"))
    }

    @Test func rowsComeBackInTheirOwnOrder() async throws {
        let day = try today()
        let fixture = try await setUp("- [ ] A @\(day)\n- [ ] B @\(day)\n- [ ] C @\(day)\n")
        let (session, model) = (fixture.session, fixture.model)
        defer { session.stop(); withExtendedLifetime(fixture) {} }
        model.toggle(try #require(model.sections.first?.rows[1]))
        model.toggle(try #require(model.sections.first?.rows[0]))
        #expect(await settle(model) { (try? session.vault.readNote(at: "A.md").contains("- [x] A")) == true })
        try? await Task.sleep(for: .milliseconds(400))
        await model.reload()
        #expect(names(model) == ["A", "B", "C"] && states(model) == [.done, .done, .open])
    }
}
