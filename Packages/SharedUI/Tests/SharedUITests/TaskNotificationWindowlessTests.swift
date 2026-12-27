import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// What iOS needs of the notification service: a permission that cannot be asked for in the background, a plan from
/// the files as they are, a click shown in the window used last and buttons pressed while no window has the vault.
@MainActor
struct TaskNotificationWindowlessTests {
    private let note = "- [ ] water the plants @2026-12-12 10:00\n"

    private func response(
        _ harness: Harness, _ kind: TaskNotificationResponse.Kind
    ) throws -> TaskNotificationResponse {
        let reminder = try #require(harness.center.pending.first)
        return TaskNotificationResponse(
            kind: kind, vaultID: reminder.vaultID, taskID: reminder.reminder.id,
            notePath: reminder.reminder.notePath, line: reminder.reminder.line, source: reminder.reminder.source)
    }

    @Test func thePermissionIsNotAskedForInTheBackground() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        var inFront = false
        harness.service.mayAskPermission = { inFront }
        await harness.plan()
        #expect(harness.center.asked == 0)
        #expect(harness.center.replaced.isEmpty)

        inFront = true
        await harness.service.replan()
        #expect(harness.center.asked == 1)
        #expect(harness.center.pending.count == 1)
    }

    @Test func planningFromDiskSeesAChangeTheWatcherHasNotReported() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        try harness.folder.write("b.md", "- [ ] call @2026-12-13 10:00\n")
        let revision = harness.session.indexRevision
        await harness.service.replanFromDisk()
        #expect(harness.session.indexRevision > revision)
        #expect(harness.center.pending.map(\.reminder.text) == ["water the plants", "call"])
    }

    @Test func aPlanAskedForDuringAnotherOneIsMadeBeforeItReturns() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        async let first: Void = harness.service.replan()
        async let second: Void = harness.service.replan()
        _ = await (first, second)
        #expect(harness.center.pending.count == 1)
    }

    @Test func aClickOpensTheNoteAndSaysSo() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        var opened: [VaultSession] = []
        harness.service.noteOpened = { opened.append($0) }
        await harness.service.receive(try response(harness, .open))
        #expect(harness.session.openNotePath == "a.md")
        #expect(opened.count == 1)
        #expect(opened.first === harness.session)
    }

    @Test func aClickIsShownInTheWindowUsedLast() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        let second = try await makeIndexedSession(harness.folder)
        defer { second.stop() }
        harness.service.attach(second)
        harness.service.activate(second)
        await harness.service.receive(try response(harness, .open))
        #expect(second.openNotePath == "a.md")
        #expect(harness.session.openNotePath == nil)
    }

    @Test func aClickSwitchesTheWindowUsedLastThoughAnotherOneHasTheVault() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        let other = try await Harness(["b.md": "b\n"])
        defer { other.stop() }
        harness.service.attach(other.session)
        harness.service.activate(other.session)
        let click = try response(harness, .open)
        await harness.service.receive(click)
        #expect(harness.session.openNotePath == nil)
        #expect(harness.service.vaultToOpen(current: harness.session, isOpening: false) == nil)
        #expect(harness.service.claimVaultToOpen(current: other.session, isOpening: false) == click.vaultID)

        // The window of the user opens the vault: the note goes there, not to the window that had it.
        harness.service.detach(other.session)
        let opened = try await makeIndexedSession(harness.folder)
        defer { opened.stop() }
        harness.service.activate(opened)
        harness.service.attach(opened)
        #expect(await eventually { opened.openNotePath == "a.md" })
        #expect(harness.session.openNotePath == nil)
    }

    @Test func aButtonWithoutAWindowOpensTheVaultAndPlansAgain() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        let response = try response(harness, .action(.done))
        harness.service.detach(harness.session)
        var closed = 0
        harness.service.openForAction = { id in
            guard id == response.vaultID else { return nil }
            return BackgroundVault(session: harness.session) { closed += 1 }
        }
        await harness.service.receive(response)
        #expect(try harness.read("a.md").hasPrefix("- [x] water the plants"))
        #expect(harness.center.pending.isEmpty)
        #expect(closed == 1)
    }

    @Test func aFailedButtonWithoutAWindowIsShownByTheNextWindow() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        let response = try response(harness, .action(.done))
        harness.service.detach(harness.session)
        try harness.folder.write("a.md", "- [ ] something else\n")
        harness.service.openForAction = { _ in BackgroundVault(session: harness.session) {} }
        await harness.service.receive(response)
        harness.service.attach(harness.session)
        #expect(harness.service.failureToShow(in: harness.session) != nil)
    }

    @Test func aVaultOpenedWithoutAWindowDoesNotTakeAWaitingClick() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.plan()
        let click = try response(harness, .open)
        harness.service.detach(harness.session)
        await harness.service.receive(click)
        #expect(harness.service.hasWaitingOpen)

        await harness.service.replanFromDisk(adding: harness.session)
        #expect(harness.session.openNotePath == nil)
        #expect(harness.service.hasWaitingOpen)
        #expect(harness.service.requestedVaultID == click.vaultID)
    }

    @Test func aWriteOutsideAWindowUsesItsVaultAndSends() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        var sent = 0
        var closed = 0
        harness.service.sendChanges = { _ in
            sent += 1
            return true
        }
        harness.service.openForAction = { _ in BackgroundVault(session: harness.session) { closed += 1 } }
        var worked: [VaultSession] = []
        // No window has the vault: it is opened for the write and closed again.
        await harness.service.withVault(harness.session.vault.id) {
            worked.append($0)
            await harness.service.sendWritten($0)
        }
        #expect(worked.count == 1 && worked.first === harness.session)
        #expect(closed == 1)
        #expect(sent == 1)
        #expect(harness.service.unsentVaults.isEmpty)
        // A window has it: its session is used, nothing is opened, and nothing is sent when nothing was written.
        harness.service.attach(harness.session)
        await harness.service.withVault(harness.session.vault.id) { worked.append($0) }
        #expect(worked.count == 2)
        #expect(closed == 1)
        #expect(sent == 1)
    }

    @Test func aPlanWithoutAWindowSpeaksOnlyForItsVault() async throws {
        let harness = try await Harness(["a.md": note])
        defer { harness.stop() }
        await harness.service.replanFromDisk(adding: harness.session)
        #expect(harness.center.replacedVaults.last == [harness.session.vault.id])
        // The first window hands over the whole plan, also when it is the same one.
        await harness.plan()
        #expect(harness.center.replaced.count == 2)
        #expect(harness.center.replacedVaults.last == .some(nil))
    }

    @Test func theRemindersOfOtherVaultsStayWithinTheLimit() {
        let mine = UUID()
        let other = UUID()
        func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
        let pending = [
            PendingNotification(identifier: "gone", vaultID: mine, fireDate: date(1)),
            PendingNotification(identifier: "near", vaultID: other, fireDate: date(2)),
            PendingNotification(identifier: "far", vaultID: other, fireDate: date(9)),
        ]
        let change = PendingReplacement(pending: pending, wanted: ["new": date(3)], vaults: [mine], limit: 2)
        #expect(change.remove == ["gone", "far"])
        #expect(change.add == ["new"])
        let whole = PendingReplacement(pending: pending, wanted: ["new": date(3)], vaults: nil, limit: 2)
        #expect(whole.remove == ["gone", "near", "far"])
    }

    @Test func aVaultOpenedInTheBackgroundIsNotTheLastUsedOne() async throws {
        let store = InMemoryVaultStore()
        let bookmarks = FakeBookmarks()
        let first = try TempFolder()
        let second = try TempFolder()
        func model() -> AppModel {
            AppModel(
                store: store, bookmarks: bookmarks.service,
                welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") }, watcherBackend: .polling(interval: 0.1))
        }
        let foreground = model()
        await foreground.open(folder: first.url)
        let other = try #require(foreground.session?.vault.id)
        await foreground.open(folder: second.url)
        let last = try #require(foreground.session?.vault.id)
        foreground.shutdown()

        let background = model()
        background.remembersOpenedVaults = false
        #expect(await background.open(recentID: other))
        background.shutdown()
        #expect(store.lastVaultID == last)
    }

    @Test func theSettingsOfferTheStoredSnoozeAndKeepTheTime() {
        var preferences = TaskNotificationPreferences()
        #expect(preferences.snoozeChoices == [15, 30, 60, 120])
        preferences.snoozeMinutes = 45
        #expect(preferences.snoozeChoices == [15, 30, 45, 60, 120])
        preferences.defaultTime = TaskTime(hour: 7, minute: 30) ?? preferences.defaultTime
        let date = preferences.defaultTimeDate
        preferences.defaultTime = ReminderSettings.defaultTime
        preferences.defaultTimeDate = date
        #expect(preferences.defaultTime == TaskTime(hour: 7, minute: 30))
    }
}
