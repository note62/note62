import Foundation
import SyncKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// Every place where a response or the change of a button can wait: each response is delivered exactly once, and what
/// a button wrote is sent.
@MainActor
struct TaskNotificationDeliveryTests {
    private let note = "- [ ] water the plants @2026-12-12 10:00 every day\n"

    /// What was sent and what was shown.
    private final class Log {
        var sent: [UUID] = []
        var sends = true
        var opened: [VaultSession] = []
    }

    private func setUp(_ text: String? = nil) async throws -> (Harness, Log) {
        let harness = try await Harness(["a.md": text ?? note])
        let log = Log()
        harness.service.sendChanges = {
            log.sent.append($0.vault.id)
            return log.sends
        }
        harness.service.noteOpened = { log.opened.append($0) }
        await harness.plan()
        return (harness, log)
    }

    private func response(
        _ harness: Harness, _ kind: TaskNotificationResponse.Kind
    ) throws -> TaskNotificationResponse {
        let reminder = try #require(harness.center.pending.first)
        return TaskNotificationResponse(
            kind: kind, vaultID: reminder.vaultID, taskID: reminder.reminder.id,
            notePath: reminder.reminder.notePath, line: reminder.reminder.line, source: reminder.reminder.source)
    }

    /// A recurring task completed once: one done line and one next occurrence.
    private func completions(_ harness: Harness) throws -> Int {
        try harness.read("a.md").components(separatedBy: "- [x]").count - 1
    }

    private func window(_ harness: Harness) async throws -> VaultSession {
        let session = try await makeIndexedSession(harness.folder)
        harness.service.attach(session)
        return session
    }

    @Test func theDateOfTheReminderTravelsWithTheNotificationToTheNote() async throws {
        let parsed = UserNotificationsCenter.response(
            in: [
                "vault": UUID().uuidString, "task": "t", "path": "a.md", "line": 0, "source": "s",
                "date": "2040-06-01",
            ], action: TaskReminderAction.done.rawValue)
        #expect(parsed?.occurrence == TaskDate("2040-06-01"))

        let (harness, _) = try await setUp()
        defer { harness.stop() }
        let session = try await window(harness)
        defer { session.stop() }
        var done = try response(harness, .action(.done))
        done.occurrence = TaskDate("2040-06-01")
        await harness.service.perform(done, in: session)
        #expect(try harness.read("a.md").hasPrefix("- [ ] water the plants @2040-06-02 10:00 every day\n"))
    }

    @Test func aButtonWithWindowsAttachedIsCarriedOutAndSentOnce() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let second = try await window(harness)
        defer { second.stop() }
        var openedWithoutWindow = 0
        harness.service.openForAction = { _ in
            openedWithoutWindow += 1
            return nil
        }
        await harness.service.receive(try response(harness, .action(.done)))
        #expect(try completions(harness) == 1)
        #expect(log.sent == [harness.session.vault.id])
        #expect(harness.service.unsentVaults.isEmpty)
        #expect(openedWithoutWindow == 0)
    }

    @Test func aButtonOfAnotherVaultLeavesTheWindowAloneAndIsSent() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let click = try response(harness, .action(.done))
        harness.service.detach(harness.session)
        let other = try await Harness(["b.md": "b\n"])
        defer { other.stop() }
        harness.service.attach(other.session)
        harness.service.activate(other.session)
        harness.service.openForAction = { _ in BackgroundVault(session: harness.session) {} }
        await harness.service.receive(click)
        #expect(try completions(harness) == 1)
        #expect(log.sent == [harness.session.vault.id])
        #expect(harness.service.claimVaultToOpen(current: other.session, isOpening: false) == nil)
    }

    @Test func aChangeThatDidNotGetOutStaysUntilItDoes() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        log.sends = false
        await harness.service.receive(try response(harness, .action(.done)))
        #expect(harness.service.unsentVaults == [harness.session.vault.id])
        // Kept across launches: the app may be ended while it sends.
        let later = TaskNotificationService(
            center: FakeNotificationCenter(), defaults: harness.defaults,
            strings: { TaskNotificationStrings(done: "", snooze: "", tomorrow: "") })
        #expect(later.unsentVaults == [harness.session.vault.id])
        log.sends = true
        await harness.service.send(harness.session)
        #expect(later.unsentVaults.isEmpty)
    }

    @Test func aButtonWhoseVaultCannotBeOpenedWaitsForAWindowAndRunsOnce() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let click = try response(harness, .action(.done))
        harness.service.detach(harness.session)
        harness.service.openForAction = { _ in nil }
        await harness.service.receive(click)
        #expect(try completions(harness) == 0)
        #expect(log.sent.isEmpty)

        harness.service.attach(harness.session)
        #expect(await eventually { !log.sent.isEmpty })
        let second = try await window(harness)
        defer { second.stop() }
        harness.service.activate(second)
        harness.service.detach(second)
        #expect(try completions(harness) == 1)
        #expect(log.sent == [harness.session.vault.id])
    }

    @Test func aButtonOfALockedNoteWritesNothingAndSaysSoOnce() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        var click = try response(harness, .action(.done))
        click.notePath = "a.md.n62lock"
        click.taskID = "unknown"
        harness.service.detach(harness.session)
        harness.service.openForAction = { _ in BackgroundVault(session: harness.session) {} }
        await harness.service.receive(click)
        #expect(log.sent.isEmpty)
        harness.service.attach(harness.session)
        #expect(harness.service.actionFailures.count == 1)
        #expect(harness.service.failureToShow(in: harness.session) != nil)
    }

    @Test func aClickWithoutAWindowIsShownOnce() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let click = try response(harness, .open)
        harness.service.detach(harness.session)
        await harness.service.receive(click)
        harness.service.attach(harness.session)
        #expect(await eventually { !log.opened.isEmpty })
        let second = try await window(harness)
        defer { second.stop() }
        harness.service.activate(second)
        harness.service.detach(second)
        #expect(log.opened.count == 1)
        #expect(!harness.service.hasWaitingOpen)
    }

    @Test func aWaitingClickIsShownWhenItsWindowComesToTheFront() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let other = try await Harness(["b.md": "b\n"])
        defer { other.stop() }
        harness.service.attach(other.session)
        harness.service.activate(other.session)
        await harness.service.receive(try response(harness, .open))
        #expect(log.opened.isEmpty)
        harness.service.activate(harness.session)
        #expect(await eventually { !log.opened.isEmpty })
        harness.service.activate(harness.session)
        #expect(log.opened.count == 1)
        #expect(log.opened.first === harness.session)
        #expect(!harness.service.hasWaitingOpen)
    }

    @Test func aWaitingClickGoesOnWhenTheWindowInFrontCloses() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        let other = try await Harness(["b.md": "b\n"])
        defer { other.stop() }
        harness.service.attach(other.session)
        harness.service.activate(other.session)
        await harness.service.receive(try response(harness, .open))
        harness.service.detach(other.session)
        #expect(await eventually { log.opened.first === harness.session })
        #expect(log.opened.count == 1)
    }

    @Test func sendingReturnsOnlyWhenTheChangeIsOnTheServer() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        try rig.folder.write("new.md", "written by a button\n")
        #expect(await service.sendWrittenChanges())
        #expect(await rig.backend.server.text("new.md") == "written by a button\n")
        service.stop()
        // A service that cannot run (the time is up, the window is gone) says that nothing was sent.
        #expect(await service.sendWrittenChanges() == false)
    }

    @Test func aNoteTheRunPutOffIsNotReportedSent() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        defer { service.stop() }
        #expect(await eventually { service.indicator == .synced })
        let server = rig.backend.server
        // Another device writes the note before every write of ours: the run gives up and leaves it for later.
        rig.backend.adapterHooks.setInterleave { operation, path in
            if operation == "write", path == "new.md" { await server.put(path, "another device \(UUID())\n") }
        }
        try rig.folder.write("new.md", "written by a button\n")
        #expect(await service.sendWrittenChanges() == false)
        #expect(service.deferredFiles == ["new.md"])
        #expect(service.failure == nil && service.failedFiles.isEmpty)
    }

    @Test func aRefreshKeepsTheWaitingChangeUntilItIsKnownToBeSent() async throws {
        let (harness, log) = try await setUp()
        defer { harness.stop() }
        log.sends = false
        await harness.service.send(harness.session)
        // The run of the refresh reports no failure also when nothing went out.
        await harness.service.synchronize(harness.session)
        #expect(harness.service.unsentVaults == [harness.session.vault.id])
        log.sends = true
        await harness.service.synchronize(harness.session)
        #expect(harness.service.unsentVaults.isEmpty)
        #expect(log.sent.count == 3)
    }

    @Test func anEarlierSendThatSucceedsDoesNotClearTheChangeOfALaterOne() async throws {
        let (harness, _) = try await setUp()
        defer { harness.stop() }
        var answers: [CheckedContinuation<Bool, Never>] = []
        harness.service.sendChanges = { _ in await withCheckedContinuation { answers.append($0) } }
        let first = Task { await harness.service.send(harness.session) }
        #expect(await eventually { answers.count == 1 })
        // A second button writes while the first change is being sent; its run fails.
        let second = Task { await harness.service.send(harness.session) }
        #expect(await eventually { answers.count == 2 })
        answers[0].resume(returning: true)
        await first.value
        answers[1].resume(returning: false)
        await second.value
        #expect(harness.service.unsentVaults == [harness.session.vault.id])
    }

    @Test func theChangeOfAButtonWaitsBeforeTheReplanning() async throws {
        let (harness, _) = try await setUp()
        defer { harness.stop() }
        var answers: [CheckedContinuation<Bool, Never>] = []
        harness.service.sendChanges = { _ in await withCheckedContinuation { answers.append($0) } }
        var arranged = 0
        harness.service.changeWaits = { _ in arranged += 1 }
        let earlier = Task { await harness.service.send(harness.session) }
        #expect(await eventually { answers.count == 1 })
        var planning: CheckedContinuation<Void, Never>?
        harness.center.beforeReplace = { await withCheckedContinuation { planning = $0 } }
        let click = try response(harness, .action(.done))
        let button = Task { await harness.service.receive(click) }
        #expect(await eventually { planning != nil })
        // The app may be ended here: the retry is arranged, and an earlier send does not answer for this change.
        #expect(arranged == 1)
        answers[0].resume(returning: true)
        await earlier.value
        #expect(harness.service.unsentVaults == [harness.session.vault.id])
        harness.center.beforeReplace = nil
        planning?.resume()
        #expect(await eventually { answers.count == 2 })
        answers[1].resume(returning: true)
        await button.value
        #expect(harness.service.unsentVaults.isEmpty)
    }
}
