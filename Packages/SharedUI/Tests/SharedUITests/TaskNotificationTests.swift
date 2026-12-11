import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// A notification center that remembers what it was asked.
@MainActor
final class FakeNotificationCenter: TaskNotificationCenter {
    var onResponse: (@MainActor (TaskNotificationResponse) -> Void)?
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
    func replacePending(with reminders: [ScheduledReminder]) async { replaced.append(reminders) }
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
private final class Harness {
    let folder: TempFolder
    let session: VaultSession
    let center = FakeNotificationCenter()
    let service: TaskNotificationService
    let clock: ClockBox
    let defaults: UserDefaults
    let notifications = NotificationCenter()

    final class ClockBox {
        var now: Date
        var zone: TimeZone
        init(now: Date, zone: TimeZone) {
            self.now = now
            self.zone = zone
        }
    }

    init(_ notes: [String: String], now: String = "2026-12-11 09:00", zone: TimeZone = prague) async throws {
        folder = try TempFolder()
        for (path, text) in notes { try folder.write(path, text) }
        session = try await makeIndexedSession(folder)
        let box = ClockBox(now: moment(now, in: zone), zone: zone)
        clock = box
        defaults = UserDefaults(suiteName: "note62-notification-tests-" + UUID().uuidString)!
        let center = center
        service = TaskNotificationService(
            center: center, defaults: defaults,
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
        let h = try await Harness(["A.md": "# Note\n- [ ] no date\n"])
        defer { h.stop() }
        await h.plan()
        #expect(h.center.asked == 0)
        #expect(h.center.pending.isEmpty)
        // The old notifications of an earlier run are cleared, though.
        #expect(h.center.replaced.count == 1)
    }

    @Test func permissionIsAskedForWhenThereIsSomethingToPlan() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n- [ ] pay @2026-12-12\n"])
        defer { h.stop() }
        await h.plan()
        #expect(h.center.asked == 1)
        #expect(h.center.pending.map(\.reminder.text) == ["call", "pay"])
        #expect(h.center.pending.map(\.reminder.fireDate) == [moment("2026-12-11 14:30"), moment("2026-12-12 08:00")])
        #expect(h.center.pending[0].noteName == "A")
        #expect(h.center.pending[0].vaultID == h.session.vault.id)
        #expect(h.service.authorization == .authorized)
        await h.service.replan()
        #expect(h.center.asked == 1)
    }

    @Test func aRefusedPermissionSchedulesNothing() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        h.center.allowsWhenAsked = false
        await h.plan()
        #expect(h.center.asked == 1)
        #expect(h.center.replaced.isEmpty)
        #expect(h.service.authorization == .denied)
        await h.service.replan()
        #expect(h.center.asked == 1)
    }

    @Test func samePlanIsNotHandedOverTwice() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        await h.plan()
        await h.service.replan()
        #expect(h.center.replaced.count == 1)
    }

    @Test func turningNotificationsOffClearsThePlan() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        await h.plan()
        h.service.preferences.enabled = false
        await h.service.replan()
        #expect(h.center.pending.isEmpty)
        #expect(h.center.replaced.count == 2)
        #expect(TaskNotificationPreferences.load(from: h.defaults).enabled == false)
        h.service.preferences.enabled = true
        await h.service.replan()
        #expect(h.center.pending.count == 1)
    }

    @Test func theDefaultTimeAndTheSwitchForTasksWithoutTimeAreUsed() async throws {
        let h = try await Harness(["A.md": "- [ ] pay @2026-12-12\n- [ ] call @2026-12-12 10:00\n"])
        defer { h.stop() }
        h.service.preferences.defaultTime = TaskTime(hour: 7, minute: 30)!
        await h.plan()
        #expect(h.center.pending.map(\.reminder.fireDate) == [moment("2026-12-12 07:30"), moment("2026-12-12 10:00")])
        h.service.preferences.notifyWithoutTime = false
        await h.service.replan()
        #expect(h.center.pending.map(\.reminder.text) == ["call"])
    }

    @Test func aChangeOfTheTimeZoneIsPlannedAgain() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        await h.plan()
        #expect(h.center.pending[0].reminder.fireDate == moment("2026-12-11 14:30", in: prague))
        h.clock.zone = newYork
        // The system announces the change; the plan itself is made after the debounce, here at once.
        h.notifications.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await h.service.replan()
        #expect(h.center.replaced.count == 2)
        #expect(h.center.pending[0].reminder.fireDate == moment("2026-12-11 14:30", in: newYork))
        #expect(h.center.pending[0].reminder.time.description == "14:30")
    }

    @Test func aTimeThatPassedIsNotPlannedAndARecurringTaskGoesOn() async throws {
        let h = try await Harness(
            ["A.md": "- [ ] once @2026-12-11 08:00\n- [ ] water @2026-12-01 08:00 every day\n"], now: "2026-12-11 09:00")
        defer { h.stop() }
        await h.plan()
        #expect(h.center.pending.map(\.reminder.text) == ["water"])
        #expect(h.center.pending[0].reminder.fireDate == moment("2026-12-12 08:00"))
        // The clock moves on (after waking up): today's occurrence is over, tomorrow's is still ahead.
        h.clock.now = moment("2026-12-11 23:00")
        await h.service.replan()
        #expect(h.center.pending[0].reminder.fireDate == moment("2026-12-12 08:00"))
    }

    @Test func thereAreAtMostSixtyReminders() async throws {
        var text = ""
        for day in 0..<80 { text += "- [ ] t\(day) @2027-\(String(format: "%02d", 1 + day / 28))-\(String(format: "%02d", 1 + day % 28)) 09:00\n" }
        let h = try await Harness(["A.md": text])
        defer { h.stop() }
        await h.plan()
        #expect(h.center.pending.count == 60)
        #expect(h.center.pending.first?.reminder.text == "t0")
    }

    @Test func tasksOfLockedNotesAreNeverScheduled() async throws {
        let h = try await Harness([
            "Plain.md": "- [ ] open @2026-12-12 10:00\n",
            "Diary.md.n62lock": "- [ ] secret @2026-12-12 11:00\n",
        ])
        defer { h.stop() }
        await h.plan()
        #expect(h.center.pending.map(\.reminder.text) == ["open"])
        #expect(!h.center.pending.contains { $0.noteName.contains("Diary") || $0.reminder.text.contains("secret") })
    }

    @Test func aDeliveredNotificationOfAFinishedTaskIsRemoved() async throws {
        let h = try await Harness([
            "A.md": "- [x] finished @2026-12-11 08:00 done:2026-12-11\n- [ ] open @2026-12-11 08:30\n- [ ] later @2026-12-12 08:00\n"
        ])
        defer { h.stop() }
        let notes = try #require(await h.session.index?.notes())
        let tasks = try await h.session.index?.tasks(inNote: try #require(notes.first { $0.path == "A.md" }).id) ?? []
        let finished = try #require(tasks.first { $0.task.text == "finished" })
        let open = try #require(tasks.first { $0.task.text == "open" })
        let vault = h.session.vault.id
        h.center.delivered = [
            DeliveredReminder(vaultID: vault, taskID: finished.id), DeliveredReminder(vaultID: vault, taskID: open.id),
            DeliveredReminder(vaultID: UUID(), taskID: "other vault"),
        ]
        await h.plan()
        #expect(h.center.removed == [DeliveredReminder(vaultID: vault, taskID: finished.id)])
    }

    @Test func theButtonsAreTitled() async throws {
        let h = try await Harness([:])
        defer { h.stop() }
        #expect(h.center.strings?.done == "Done")
    }
}

@MainActor
@Suite struct TaskNotificationActionTests {
    private func response(_ h: Harness, _ action: TaskNotificationResponse.Kind, text: String, path: String = "A.md") async throws
        -> TaskNotificationResponse
    {
        let notes = try #require(await h.session.index?.notes())
        let tasks = try await h.session.index?.tasks(inNote: try #require(notes.first { $0.path == path }).id) ?? []
        let task = try #require(tasks.first { $0.task.text == text })
        return TaskNotificationResponse(
            kind: action, vaultID: h.session.vault.id, taskID: task.id, notePath: path, line: task.line,
            source: task.task.source)
    }

    @Test func doneMarksTheTaskInTheFile() async throws {
        let h = try await Harness(["A.md": "# Note\n- [ ] call @2026-12-11 14:30\n- [ ] other\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.done), text: "call")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "# Note\n- [x] call @2026-12-11 14:30 done:2026-12-11\n- [ ] other\n")
        #expect(h.service.lastActionFailure == nil)
    }

    @Test func doneOnARecurringTaskStartsTheNextOccurrence() async throws {
        let h = try await Harness(["A.md": "- [ ] water @2026-12-11 08:00 every week\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.done), text: "water")
        await h.service.perform(r, in: h.session)
        #expect(
            try h.read("A.md")
                == "- [ ] water @2026-12-18 08:00 every week\n- [x] water @2026-12-11 08:00 every week done:2026-12-11\n")
    }

    @Test func snoozeMovesTheTimeByTheConfiguredLength() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.snooze), text: "call")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "- [ ] call @2026-12-11 10:00\n")
    }

    @Test func snoozeUsesTheLengthFromTheSettings() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        h.service.preferences.snoozeMinutes = 15
        let r = try await response(h, .action(.snooze), text: "call")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "- [ ] call @2026-12-11 09:15\n")
    }

    @Test func tomorrowMovesTheDate() async throws {
        let h = try await Harness(["A.md": "- [ ] pay @2026-12-11\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.tomorrow), text: "pay")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "- [ ] pay @2026-12-12\n")
    }

    @Test func anActionFindsTheTaskAfterTheNoteWasEdited() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.done), text: "call")
        try h.folder.write("A.md", "A new first line\n- [ ] call @2026-12-11 14:30\n")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "A new first line\n- [x] call @2026-12-11 14:30 done:2026-12-11\n")
    }

    @Test func anActionChangesNothingWhenTheTaskIsGone() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .action(.done), text: "call")
        try h.folder.write("A.md", "- [ ] something else\n")
        await h.service.perform(r, in: h.session)
        #expect(try h.read("A.md") == "- [ ] something else\n")
    }

    @Test func aClickOpensTheNoteAtTheTask() async throws {
        let h = try await Harness(["A.md": "# Note\n\n- [ ] call @2026-12-11 14:30\n", "B.md": "b\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = try await response(h, .open, text: "call")
        h.center.onResponse?(r)
        for _ in 0..<100 where h.session.selection != "A.md" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(h.session.selection == "A.md")
    }

    @Test func aResponseBeforeTheVaultIsOpenWaitsForIt() async throws {
        let h = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { h.stop() }
        let r = try await response(h, .action(.done), text: "call")
        h.center.onResponse?(r)
        #expect(try h.read("A.md") == "- [ ] call @2026-12-11 14:30\n")
        h.service.attach(h.session)
        for _ in 0..<100 where try h.read("A.md").contains("[ ]") { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try h.read("A.md") == "- [x] call @2026-12-11 14:30 done:2026-12-11\n")
    }

    @Test func aTaskInALockedNoteIsNotChangedByAButton() async throws {
        let h = try await Harness(["A.md": "x\n", "Diary.md.n62lock": "- [ ] secret @2026-12-11 14:30\n"])
        defer { h.stop() }
        h.service.attach(h.session)
        let r = TaskNotificationResponse(
            kind: .action(.done), vaultID: h.session.vault.id, taskID: "x", notePath: "Diary.md.n62lock", line: 0,
            source: "- [ ] secret @2026-12-11 14:30")
        await h.service.perform(r, in: h.session)
        #expect(try String(contentsOf: h.folder.url.appendingPathComponent("Diary.md.n62lock"), encoding: .utf8) == "- [ ] secret @2026-12-11 14:30\n")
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
        let defaults = try #require(UserDefaults(suiteName: "note62-preferences-" + UUID().uuidString))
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
        let defaults = try #require(UserDefaults(suiteName: "note62-preferences-" + UUID().uuidString))
        defaults.set(99_999, forKey: "taskNotifications.defaultTime")
        defaults.set(0, forKey: "taskNotifications.snoozeMinutes")
        #expect(TaskNotificationPreferences.load(from: defaults) == TaskNotificationPreferences())
    }
}
