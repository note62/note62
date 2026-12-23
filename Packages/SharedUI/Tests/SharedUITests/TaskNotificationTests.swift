import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// A notification center that remembers what it was asked.
@MainActor
final class FakeNotificationCenter: TaskNotificationCenter {
    var onResponse: (@MainActor (TaskNotificationResponse) async -> Void)?
    var status = NotificationAuthorization.notDetermined
    var allowsWhenAsked = true
    var asked = 0
    var replaced: [[ScheduledReminder]] = []
    var delivered: [DeliveredReminder] = []
    var removed: [DeliveredReminder] = []
    var strings: TaskNotificationStrings?

    var pending: [ScheduledReminder] { replaced.last ?? [] }

    func authorization() async -> NotificationAuthorization { status }

    func requestAuthorization() async -> Bool {
        asked += 1
        status = allowsWhenAsked ? .authorized : .denied
        return allowsWhenAsked
    }

    func configureActions(_ strings: TaskNotificationStrings) { self.strings = strings }
    var replacedVaults: [Set<UUID>?] = []
    var beforeReplace: (@MainActor () async -> Void)?
    func replacePending(with reminders: [ScheduledReminder], ofVaults vaults: Set<UUID>?) async {
        await beforeReplace?()
        replaced.append(reminders)
        replacedVaults.append(vaults)
    }
    func deliveredReminders() async -> [DeliveredReminder] { delivered }
    func removeDelivered(_ reminders: [DeliveredReminder]) async { removed += reminders }
}

private let prague = TimeZone(identifier: "Europe/Prague")!
private let newYork = TimeZone(identifier: "America/New_York")!

private func moment(_ text: String, in zone: TimeZone = prague) -> Date {
    let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
        from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
}

/// Everything a test of the service needs: a vault with an index, a fake center, a clock and a time zone.
@MainActor
final class Harness {
    let folder: TempFolder
    let session: VaultSession
    let center = FakeNotificationCenter()
    let service: TaskNotificationService
    let clock: ClockBox
    let scratch = TestDefaults("note62-notification-tests")
    var defaults: UserDefaults { scratch.defaults }
    let notifications = NotificationCenter()

    final class ClockBox {
        var now: Date
        var zone: TimeZone
        init(now: Date, zone: TimeZone) {
            self.now = now
            self.zone = zone
        }
    }

    init(
        _ notes: [String: String], bytes: [String: Data] = [:], now: String = "2026-12-11 09:00",
        zone: TimeZone = prague
    ) async throws {
        folder = try TempFolder()
        for (path, text) in notes { try folder.write(path, text) }
        for (path, data) in bytes { try folder.writeBytes(path, Array(data)) }
        session = try await makeIndexedSession(folder)
        let box = ClockBox(now: moment(now, in: zone), zone: zone)
        clock = box
        let center = center
        service = TaskNotificationService(
            center: center, defaults: scratch.defaults,
            strings: { TaskNotificationStrings(done: "Done", snooze: "Snooze", tomorrow: "Tomorrow") },
            notifications: notifications, now: { box.now }, timeZone: { box.zone }, debounce: .seconds(3600))
    }

    func plan() async {
        service.attach(session)
        await service.replan()
    }

    func read(_ path: String) throws -> String { try session.vault.readNote(at: path) }

    func stop() { session.stop() }
}

@MainActor
@Suite struct TaskNotificationServiceTests {
    @Test func withoutTasksNothingIsScheduledAndNobodyIsAsked() async throws {
        let harness = try await Harness(["A.md": "# Note\n- [ ] no date\n"])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.asked == 0)
        #expect(harness.center.pending.isEmpty)
        // The old notifications of an earlier run are cleared, though.
        #expect(harness.center.replaced.count == 1)
    }

    @Test func permissionIsAskedForWhenThereIsSomethingToPlan() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n- [ ] pay @2026-12-12\n"])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.asked == 1)
        #expect(harness.center.pending.map(\.reminder.text) == ["call", "pay"])
        #expect(
            harness.center.pending.map(\.reminder.fireDate) == [moment("2026-12-11 14:30"), moment("2026-12-12 08:00")])
        #expect(harness.center.pending[0].noteName == "A")
        #expect(harness.center.pending[0].vaultID == harness.session.vault.id)
        #expect(harness.service.authorization == .authorized)
        await harness.service.replan()
        #expect(harness.center.asked == 1)
    }

    @Test func aVaultWithAFailedIndexDoesNotStopTheOthers() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        let broken = try TempFolder()
        try broken.write("B.md", "- [ ] lost @2026-12-11 15:30\n")
        let other = try await makeIndexedSession(broken)
        defer {
            harness.stop()
            other.stop()
        }
        other.indexState = .failed("the index cannot be opened")
        harness.service.attach(other)
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.text) == ["call"])
    }

    @Test func theRemindersOfAVaultWhoseIndexFailedStay() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        let other = try TempFolder()
        try other.write("B.md", "- [ ] kept @2026-12-11 15:30\n")
        let second = try await makeIndexedSession(other)
        defer {
            harness.stop()
            second.stop()
        }
        harness.service.attach(second)
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.text) == ["call", "kept"])
        // The index of the second vault fails: its reminder is not deleted, the plan stays whole.
        second.indexState = .failed("the index cannot be opened")
        await harness.service.replan()
        #expect(harness.center.pending.map(\.reminder.text) == ["call", "kept"])
    }

    @Test func aRefusedPermissionSchedulesNothing() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.center.allowsWhenAsked = false
        await harness.plan()
        #expect(harness.center.asked == 1)
        #expect(harness.center.replaced.isEmpty)
        #expect(harness.service.authorization == .denied)
        await harness.service.replan()
        #expect(harness.center.asked == 1)
    }

    @Test func samePlanIsNotHandedOverTwice() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        await harness.plan()
        await harness.service.replan()
        #expect(harness.center.replaced.count == 1)
    }

    @Test func turningNotificationsOffClearsThePlan() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        await harness.plan()
        harness.service.preferences.enabled = false
        await harness.service.replan()
        #expect(harness.center.pending.isEmpty)
        #expect(harness.center.replaced.count == 2)
        #expect(TaskNotificationPreferences.load(from: harness.defaults).enabled == false)
        harness.service.preferences.enabled = true
        await harness.service.replan()
        #expect(harness.center.pending.count == 1)
    }

    @Test func switchingOffClearsThePlanAlsoWhenNoVaultIsOpen() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        await harness.plan()
        harness.service.detach(harness.session)
        harness.service.preferences.enabled = false
        await harness.service.replan()
        #expect(harness.center.pending.isEmpty)
    }

    @Test func theDefaultTimeAndTheSwitchForTasksWithoutTimeAreUsed() async throws {
        let harness = try await Harness(["A.md": "- [ ] pay @2026-12-12\n- [ ] call @2026-12-12 10:00\n"])
        defer { harness.stop() }
        harness.service.preferences.defaultTime = TaskTime(hour: 7, minute: 30)!
        await harness.plan()
        #expect(
            harness.center.pending.map(\.reminder.fireDate) == [moment("2026-12-12 07:30"), moment("2026-12-12 10:00")])
        harness.service.preferences.notifyWithoutTime = false
        await harness.service.replan()
        #expect(harness.center.pending.map(\.reminder.text) == ["call"])
    }

    @Test func aChangeOfTheTimeZoneIsPlannedAgain() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending[0].reminder.fireDate == moment("2026-12-11 14:30", in: prague))
        harness.clock.zone = newYork
        // The system announces the change; the plan itself is made after the debounce, here at once.
        harness.notifications.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await harness.service.replan()
        #expect(harness.center.replaced.count == 2)
        #expect(harness.center.pending[0].reminder.fireDate == moment("2026-12-11 14:30", in: newYork))
        #expect(harness.center.pending[0].reminder.time.description == "14:30")
    }

    @Test func aTimeThatPassedIsNotPlannedAndARecurringTaskGoesOn() async throws {
        let harness = try await Harness(
            ["A.md": "- [ ] once @2026-12-11 08:00\n- [ ] water @2026-12-01 08:00 every day\n"], now: "2026-12-11 09:00"
        )
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.text) == ["water"])
        #expect(harness.center.pending[0].reminder.fireDate == moment("2026-12-12 08:00"))
        // The clock moves on (after waking up): today's occurrence is over, tomorrow's is still ahead.
        harness.clock.now = moment("2026-12-11 23:00")
        await harness.service.replan()
        #expect(harness.center.pending[0].reminder.fireDate == moment("2026-12-12 08:00"))
    }

    @Test func thereAreAtMostSixtyReminders() async throws {
        var text = ""
        for day in 0..<80 {
            text +=
                "- [ ] t\(day) @2027-\(String(format: "%02d", 1 + day / 28))-\(String(format: "%02d", 1 + day % 28)) 09:00\n"
        }
        let harness = try await Harness(["A.md": text])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.count == 60)
        #expect(harness.center.pending.first?.reminder.text == "t0")
    }

    @Test func timedTasksAreNotCutOffByManyTasksWithoutTime() async throws {
        var text = "- [ ] call @2026-12-12 10:00\n"
        for number in 0..<600 { text += "- [ ] date \(number) @2026-12-12\n" }
        let harness = try await Harness(["A.md": text])
        defer { harness.stop() }
        harness.service.preferences.notifyWithoutTime = false
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.text) == ["call"])
    }

    @Test func theQueueIsFilledAgainWhenTheFirstReminderHasFired() async throws {
        var text = ""
        for day in 0..<80 {
            text +=
                "- [ ] t\(day) @2027-\(String(format: "%02d", 1 + day / 28))-\(String(format: "%02d", 1 + day % 28)) 09:00\n"
        }
        let harness = try await Harness(["A.md": text])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.service.nextReplenish == moment("2027-01-01 09:00").addingTimeInterval(1))
        let few = try await Harness(["A.md": "- [ ] call @2026-12-12 10:00\n"])
        defer { few.stop() }
        await few.plan()
        #expect(few.service.nextReplenish == nil)
    }

    @Test func tasksOfLockedNotesAreNeverScheduled() async throws {
        let harness = try await Harness([
            "Plain.md": "- [ ] open @2026-12-12 10:00\n",
            "Diary.md.n62lock": "- [ ] secret @2026-12-12 11:00\n",
        ])
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.text) == ["open"])
        #expect(
            !harness.center.pending.contains { $0.noteName.contains("Diary") || $0.reminder.text.contains("secret") })
    }

    @Test func aDeliveredNotificationOfAFinishedTaskIsRemoved() async throws {
        let harness = try await Harness([
            "A.md":
                "- [x] finished @2026-12-11 08:00 done:2026-12-11\n- [ ] open @2026-12-11 08:30\n- [ ] later @2026-12-12 08:00\n"
        ])
        defer { harness.stop() }
        let notes = try #require(await harness.session.index?.notes())
        let tasks =
            try await harness.session.index?.tasks(inNote: try #require(notes.first { $0.path == "A.md" }).id) ?? []
        let finished = try #require(tasks.first { $0.task.text == "finished" })
        let open = try #require(tasks.first { $0.task.text == "open" })
        let vault = harness.session.vault.id
        harness.center.delivered = [
            DeliveredReminder(vaultID: vault, taskID: finished.id), DeliveredReminder(vaultID: vault, taskID: open.id),
            DeliveredReminder(vaultID: UUID(), taskID: "other vault"),
        ]
        await harness.plan()
        #expect(harness.center.removed == [DeliveredReminder(vaultID: vault, taskID: finished.id)])
    }

    @Test func theButtonsAreTitled() async throws {
        let harness = try await Harness([:])
        defer { harness.stop() }
        #expect(harness.center.strings?.done == "Done")
    }
}

@MainActor
@Suite struct TaskNotificationActionTests {
    private func response(
        _ harness: Harness, _ action: TaskNotificationResponse.Kind, text: String, path: String = "A.md"
    ) async throws -> TaskNotificationResponse {
        let notes = try #require(await harness.session.index?.notes())
        let tasks =
            try await harness.session.index?.tasks(inNote: try #require(notes.first { $0.path == path }).id) ?? []
        let task = try #require(tasks.first { $0.task.text == text })
        return TaskNotificationResponse(
            kind: action, vaultID: harness.session.vault.id, taskID: task.id, notePath: path, line: task.line,
            source: task.task.source)
    }

    @Test func doneMarksTheTaskInTheFile() async throws {
        let harness = try await Harness(["A.md": "# Note\n- [ ] call @2026-12-11 14:30\n- [ ] other\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "# Note\n- [x] call @2026-12-11 14:30 done:2026-12-11\n- [ ] other\n")
        #expect(harness.service.lastActionFailure == nil)
    }

    @Test func doneOnARecurringTaskStartsTheNextOccurrence() async throws {
        let harness = try await Harness(["A.md": "- [ ] water @2026-12-11 08:00 every week\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "water")
        await harness.service.perform(reply, in: harness.session)
        #expect(
            try harness.read("A.md")
                == "- [ ] water @2026-12-18 08:00 every week\n- [x] water @2026-12-11 08:00 every week done:2026-12-11\n"
        )
    }

    @Test func snoozeMovesTheTimeByTheConfiguredLength() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.snooze), text: "call")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 10:00\n")
    }

    @Test func snoozeUsesTheLengthFromTheSettings() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.service.preferences.snoozeMinutes = 15
        let reply = try await response(harness, .action(.snooze), text: "call")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 09:15\n")
    }

    @Test func tomorrowMovesTheDate() async throws {
        let harness = try await Harness(["A.md": "- [ ] pay @2026-12-11\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.tomorrow), text: "pay")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "- [ ] pay @2026-12-12\n")
    }

    @Test func anActionFindsTheTaskAfterTheNoteWasEdited() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        try harness.folder.write("A.md", "A new first line\n- [ ] call @2026-12-11 14:30\n")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "A new first line\n- [x] call @2026-12-11 14:30 done:2026-12-11\n")
    }

    @Test func anActionChangesNothingWhenTheTaskIsGone() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        try harness.folder.write("A.md", "- [ ] something else\n")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "- [ ] something else\n")
    }

    @Test func aNotificationThatNoLongerDescribesTheTaskChangesNothing() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.snooze), text: "call")
        try harness.folder.write("A.md", "- [ ] call @2026-12-20 10:00\n")
        let session = harness.session
        // The index knows the edited task under the same identity.
        var current: String?
        for _ in 0..<200 where current != "- [ ] call @2026-12-20 10:00" {
            try await Task.sleep(for: .milliseconds(30))
            current = try await session.index?.task(id: reply.taskID)?.task.source
        }
        #expect(current == "- [ ] call @2026-12-20 10:00")
        await harness.service.perform(reply, in: session)
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-20 10:00\n")
    }

    @Test func typedTextOfTheOpenNoteIsKeptWhenAButtonChangesTheTask() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        harness.session.open("A.md")
        #expect(await eventually { harness.session.openNote?.path == "A.md" })
        let note = try #require(harness.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("typed\n", in: note)
        #expect(note.isDirty)
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == withID("- [x] call @2026-12-11 14:30 done:2026-12-11\ntyped\n"))
    }

    @Test func aButtonDoesNotTouchANoteWithAnUnsettledConflict() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        harness.session.open("A.md")
        #expect(await eventually { harness.session.openNote?.path == "A.md" })
        let note = try #require(harness.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("typed\n", in: note)
        note.editor.externalChange("- [ ] call @2026-12-11 14:30\nelsewhere\n")
        #expect(note.conflict != nil)
        try harness.folder.write("A.md", "- [ ] call @2026-12-11 14:30\nelsewhere\n")
        await harness.service.perform(reply, in: harness.session)
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 14:30\nelsewhere\n")
        #expect(harness.service.lastActionFailure != nil)
    }

    /// A note that is being encrypted is not written by a notification action: the change would be lost with the plain
    /// file.
    @Test func anActionOnANoteThatIsBeingLockedChangesNothing() async throws {
        let harness = try await Harness(["A.md": "# Note\n- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply, in: harness.session)
        let text = try harness.read("A.md")
        #expect(text == "# Note\n- [ ] call @2026-12-11 14:30\n")
        #expect(harness.service.lastActionFailure != nil)
    }

    @Test func aClickOpensTheNoteAtTheTask() async throws {
        let harness = try await Harness(["A.md": "# Note\n\n- [ ] call @2026-12-11 14:30\n", "B.md": "b\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .open, text: "call")
        await harness.center.onResponse?(reply)
        #expect(await eventually { harness.session.selection == "A.md" })
    }

    @Test func aResponseBeforeTheVaultIsOpenWaitsForIt() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        let reply = try await response(harness, .action(.done), text: "call")
        await harness.center.onResponse?(reply)
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 14:30\n")
        harness.service.attach(harness.session)
        #expect(await eventually { (try? harness.read("A.md"))?.contains("[ ]") == false })
        #expect(try harness.read("A.md") == "- [x] call @2026-12-11 14:30 done:2026-12-11\n")
    }

    @Test func aResponseWaitsUntilTheVaultIsScanned() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] call @2026-12-11 14:30\n")
        let vault = try Vault.open(at: folder.url)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder))
        defer { session.stop() }
        let center = FakeNotificationCenter()
        let scratch = TestDefaults("note62-notification-tests")
        defer { scratch.cleanup() }
        let service = TaskNotificationService(
            center: center, defaults: scratch.defaults,
            strings: { TaskNotificationStrings(done: "Done", snooze: "Snooze", tomorrow: "Tomorrow") },
            notifications: NotificationCenter(), debounce: .seconds(3600))
        service.attach(session)
        // The session is attached before its scan: the tree is still empty and a click would be dropped.
        service.handle(
            TaskNotificationResponse(
                kind: .open, vaultID: vault.id, taskID: "x", notePath: "A.md", line: 0,
                source: "- [ ] call @2026-12-11 14:30"))
        await session.start()
        #expect(await eventually { session.selection == "A.md" })
    }

    @Test func aStaleNotificationDoesNotChangeAnotherTaskWithTheSameText() async throws {
        let harness = try await Harness(["A.md": "- [ ] call\n- [ ] call\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let notes = try #require(await harness.session.index?.notes())
        let tasks = try await harness.session.index?.tasks(inNote: try #require(notes.first).id) ?? []
        let second = try #require(tasks.first { $0.line == 1 })
        let reply = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: second.id, notePath: "A.md", line: 1,
            source: second.task.source)
        try harness.folder.write("A.md", "- [ ] call\n- [x] call done:2026-12-11\n")
        let session = harness.session
        var state: TaskState?
        for _ in 0..<200 where state != .done {
            try await Task.sleep(for: .milliseconds(30))
            state = try await session.index?.task(id: reply.taskID)?.task.state
        }
        #expect(state == .done)
        await harness.service.perform(reply, in: session)
        #expect(try harness.read("A.md") == "- [ ] call\n- [x] call done:2026-12-11\n")
        #expect(harness.service.lastActionFailure != nil)
    }

    @Test func aTaskInALockedNoteIsNotChangedByAButton() async throws {
        let harness = try await Harness(["A.md": "x\n", "Diary.md.n62lock": "- [ ] secret @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: "x", notePath: "Diary.md.n62lock", line: 0,
            source: "- [ ] secret @2026-12-11 14:30")
        await harness.service.perform(reply, in: harness.session)
        #expect(
            try String(contentsOf: harness.folder.url.appendingPathComponent("Diary.md.n62lock"), encoding: .utf8)
                == "- [ ] secret @2026-12-11 14:30\n")
    }
}

@Suite struct TaskNotificationPreferencesTests {
    @Test func theDefaultsFollowTheDocumentation() {
        let preferences = TaskNotificationPreferences()
        #expect(preferences.enabled)
        #expect(preferences.notifyWithoutTime)
        #expect(preferences.defaultTime.description == "08:00")
        #expect(preferences.snoozeMinutes == 60)
        #expect(preferences.reminderSettings.defaultTime?.description == "08:00")
    }

    @Test func theyAreStoredAndRead() throws {
        let scratch = TestDefaults("note62-preferences")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        var preferences = TaskNotificationPreferences()
        preferences.enabled = false
        preferences.notifyWithoutTime = false
        preferences.defaultTime = try #require(TaskTime(hour: 6, minute: 45))
        preferences.snoozeMinutes = 30
        preferences.save(to: defaults)
        #expect(TaskNotificationPreferences.load(from: defaults) == preferences)
        #expect(preferences.reminderSettings.defaultTime == nil)
    }

    @Test func nonsenseInTheStoreGivesTheDefaults() throws {
        let scratch = TestDefaults("note62-preferences")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        defaults.set(99_999, forKey: "taskNotifications.defaultTime")
        defaults.set(0, forKey: "taskNotifications.snoozeMinutes")
        #expect(TaskNotificationPreferences.load(from: defaults) == TaskNotificationPreferences())
    }
}
