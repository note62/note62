import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What the user is told when the button of a notification does not change the task (issue 233).
@MainActor
@Suite struct TaskNotificationFailureTests {
    private func response(
        _ harness: Harness, _ action: TaskNotificationResponse.Kind, text: String
    ) async throws -> TaskNotificationResponse {
        let notes = try #require(await harness.session.index?.notes())
        let tasks =
            try await harness.session.index?.tasks(inNote: try #require(notes.first { $0.path == "A.md" }).id) ?? []
        let task = try #require(tasks.first { $0.task.text == text })
        return TaskNotificationResponse(
            kind: action, vaultID: harness.session.vault.id, taskID: task.id, notePath: "A.md", line: task.line,
            source: task.task.source)
    }

    /// Issue 233: a failed action is shown to the user (the window of the vault), as a localized text for that vault.
    @Test func aFailedActionIsRememberedForTheWindowOfItsVaultUntilItIsDismissed() async throws {
        let harness = try await Harness(["A.md": "# Note\n- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let good = try await response(harness, .action(.done), text: "call")
        let stale = TaskNotificationResponse(
            kind: good.kind, vaultID: good.vaultID, taskID: good.taskID, notePath: good.notePath, line: good.line,
            source: "- [ ] call @2026-12-11 14:30 edited")
        await harness.service.perform(stale, in: harness.session)
        #expect(
            harness.service.lastActionFailure == String(localized: "The task is no longer where the notification says.")
        )
        #expect(harness.service.lastActionFailureVault == harness.session.vault.id)
        harness.service.dismissActionFailure()
        #expect(harness.service.lastActionFailure == nil)
        #expect(harness.service.lastActionFailureVault == nil)
    }

    @Test func aSuccessfulActionClearsTheFailureOfTheOneBefore() async throws {
        let harness = try await Harness(["A.md": "# Note\n- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let good = try await response(harness, .action(.done), text: "call")
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(good, in: harness.session)
        #expect(
            harness.service.lastActionFailure == String(localized: "The note is being locked, so nothing was written."))
        harness.session.pathsBeingLocked.removeAll()
        await harness.service.perform(good, in: harness.session)
        #expect(harness.service.lastActionFailure == nil)
        #expect(harness.service.lastActionFailureVault == nil)
    }

    @Test func aNoteWithUnsavedChangesThatCannotBeWrittenReportsIt() async throws {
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
        await harness.service.perform(reply, in: harness.session)
        #expect(
            harness.service.lastActionFailure
                == String(localized: "The note has unsaved changes that could not be written."))
    }
}
