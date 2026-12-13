import Foundation
import Observation
import Testing
import VaultKit

@testable import SharedUI

/// What the user is told when the button of a notification does not change the task (issue 233): every failure waits
/// for its vault until the user confirms it.
@MainActor
@Suite struct TaskNotificationFailureTests {
    private static let done = "- [ ] call @2026-12-11 14:30"

    /// A response whose task is not in the index (the place is the one of the notification): the action reaches the
    /// checks of the note.
    private func reply(in session: VaultSession, path: String = "A.md") -> TaskNotificationResponse {
        TaskNotificationResponse(
            kind: .action(.done), vaultID: session.vault.id, taskID: "none", notePath: path, line: 0,
            source: Self.done)
    }

    private func lockedMessage() -> String { String(localized: "The note is being locked, so nothing was written.") }

    @Test func failuresWaitInOrderUntilTheUserConfirmsEachAndALaterActionDoesNotRemoveThem() async throws {
        let harness = try await Harness(["A.md": "# Note\n" + Self.done + "\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        let stale = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: "none", notePath: "Gone.md", line: 0,
            source: Self.done)
        harness.session.pathsBeingLocked.removeAll()
        await harness.service.perform(stale, in: harness.session)
        #expect(harness.service.actionFailures.count == 2)
        #expect(harness.service.actionFailures.first?.message == lockedMessage())
        // An action that goes well does not remove what the user has not seen.
        let good = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: "none", notePath: "A.md", line: 1,
            source: Self.done)
        await harness.service.perform(good, in: harness.session)
        #expect(harness.service.actionFailures.count == 2)
        let first = try #require(harness.service.failureToShow(in: harness.session))
        #expect(first.message == lockedMessage())
        harness.service.dismissActionFailure(first.id)
        #expect(harness.service.actionFailures.count == 1)
        #expect(harness.service.failureToShow(in: harness.session)?.id != first.id)
    }

    @Test func aTaskInALockedNoteReportsThatNotificationsCannotChangeIt() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        await harness.service.perform(reply(in: harness.session, path: "S.md.n62lock"), in: harness.session)
        #expect(
            harness.service.lastActionFailure
                == String(localized: "The task is in a locked note, so the notification cannot change it."))
    }

    @Test func aFailureIsShownOnlyByTheWindowOfItsVault() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        let otherFolder = try TempFolder()
        try otherFolder.write("B.md", "# B\n")
        let other = try await makeIndexedSession(otherFolder)
        defer {
            harness.stop()
            other.stop()
        }
        harness.service.attach(harness.session)
        harness.service.attach(other)
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        other.pathsBeingLocked.insert("B.md")
        await harness.service.perform(reply(in: other, path: "B.md"), in: other)
        #expect(harness.service.actionFailures.count == 2)
        #expect(harness.service.failureToShow(in: harness.session)?.vaultID == harness.session.vault.id)
        #expect(harness.service.failureToShow(in: other)?.vaultID == other.vault.id)
        #expect(harness.service.failureToShow(in: harness.session)?.id != harness.service.failureToShow(in: other)?.id)
    }

    @Test func aVaultOpenInTwoWindowsShowsTheFailureInTheFirstOneOnly() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        let second = try await makeIndexedSession(harness.folder)
        defer {
            harness.stop()
            second.stop()
        }
        harness.service.attach(harness.session)
        harness.service.attach(second)
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        #expect(harness.service.failureToShow(in: harness.session) != nil)
        #expect(harness.service.failureToShow(in: second) == nil)
        // The first window closes: the second one takes the failure over.
        harness.service.detach(harness.session)
        #expect(harness.service.failureToShow(in: second) != nil)
    }

    @Test func aFailureOfAVaultThatWasClosedIsNotShownLater() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        #expect(harness.service.actionFailures.count == 1)
        harness.service.detach(harness.session)
        #expect(harness.service.actionFailures.isEmpty)
    }

    @Test func aNoteWithUnsavedChangesThatCannotBeWrittenReportsIt() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.session.open("A.md")
        #expect(await eventually { harness.session.openNote?.path == "A.md" })
        let note = try #require(harness.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("typed\n", in: note)
        note.editor.externalChange("- [ ] call @2026-12-11 14:30\nelsewhere\n")
        #expect(note.conflict != nil)
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        #expect(
            harness.service.lastActionFailure
                == String(localized: "The note has unsaved changes that could not be written."))
    }

    /// Codex finding (PR 294): the window that takes a failure over when the first one closes is told by observation.
    @Test func theWindowThatTakesAFailureOverIsToldByObservation() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        let second = try await makeIndexedSession(harness.folder)
        defer {
            harness.stop()
            second.stop()
        }
        harness.service.attach(harness.session)
        harness.service.attach(second)
        harness.session.pathsBeingLocked.insert("A.md")
        await harness.service.perform(reply(in: harness.session), in: harness.session)
        #expect(harness.service.failureToShow(in: second) == nil)
        let changed = Box(false)
        withObservationTracking {
            _ = harness.service.failureToShow(in: second)
        } onChange: {
            changed.value = true
        }
        harness.service.detach(harness.session)
        #expect(changed.value)
        #expect(harness.service.failureToShow(in: second) != nil)
    }

    /// Codex finding (PR 294): an action that ends after the last window of its vault was closed leaves no failure.
    @Test func anActionThatEndsAfterItsVaultWasDetachedLeavesNoFailure() async throws {
        let harness = try await Harness(["A.md": "# Note\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.session.pathsBeingLocked.insert("A.md")
        let response = reply(in: harness.session)
        let session = harness.session
        let service = harness.service
        let running = Task { await service.perform(response, in: session) }
        // The window closes before the action goes on: it does not run before this task gives up the main actor.
        service.detach(session)
        await running.value
        #expect(service.actionFailures.isEmpty)
    }
}

/// A notification of a vault that no window has open asks the window to open it, one vault at a time (issue 242).
@MainActor
@Suite struct TaskNotificationVaultRequestTests {
    private func response(vault: UUID) -> TaskNotificationResponse {
        TaskNotificationResponse(
            kind: .open, vaultID: vault, taskID: "x", notePath: "A.md", line: 0,
            source: "- [ ] call @2026-12-11 14:30")
    }

    @Test func aResponseOfAVaultThatIsNotOpenIsRequestedWhenTheWindowIsFree() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let other = UUID()
        harness.service.handle(response(vault: other))
        #expect(harness.service.requestedVaultID == other)
        #expect(harness.service.vaultToOpen(current: harness.session, isOpening: false) == other)
        #expect(harness.service.vaultToOpen(current: nil, isOpening: false) == other)
    }

    @Test func nothingIsOpenedWhileAVaultIsBeingOpened() async throws {
        let service = try await Harness(["A.md": "x\n"]).service
        service.handle(response(vault: UUID()))
        #expect(service.vaultToOpen(current: nil, isOpening: true) == nil)
        // The opening has ended without a vault (it failed): the request is asked again and now goes through.
        #expect(service.vaultToOpen(current: nil, isOpening: false) != nil)
    }

    @Test func aResponseOfAnOpenVaultRequestsNothing() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        harness.service.handle(response(vault: harness.session.vault.id))
        #expect(harness.service.requestedVaultID == nil)
        #expect(harness.service.vaultToOpen(current: harness.session, isOpening: false) == nil)
    }

    @Test func theWindowDoesNotSwitchWhileItsOwnVaultIsCarryingOutAResponse() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        let mine = harness.session
        let first = UUID()
        harness.service.attach(mine)
        harness.service.handle(response(vault: first))
        // The response of the shown vault is carried out (in the background) before the window moves on.
        harness.service.handle(response(vault: mine.vault.id))
        #expect(harness.service.requestedVaultID == first)
        #expect(harness.service.vaultToOpen(current: mine, isOpening: false) == nil)
        #expect(
            await waitUntil(
                watching: { _ = harness.service.revision },
                until: { harness.service.vaultToOpen(current: mine, isOpening: false) == first }))
        #expect(mine.selection == "A.md")
    }

    @Test func twoVaultsAreRequestedOneAfterTheOther() async throws {
        let service = try await Harness(["A.md": "x\n"]).service
        let first = UUID()
        let second = UUID()
        service.handle(response(vault: first))
        service.handle(response(vault: second))
        #expect(service.vaultToOpen(current: nil, isOpening: false) == first)
        service.finishOpening(first, opened: false)
        #expect(service.vaultToOpen(current: nil, isOpening: false) == second)
        service.finishOpening(second, opened: false)
        #expect(service.vaultToOpen(current: nil, isOpening: false) == nil)
    }

    @Test func aResponseForAClosedVaultChangesTheRevisionSoAStableWindowAsksAgain() async throws {
        let service = try await Harness(["A.md": "x\n"]).service
        let before = service.revision
        service.handle(response(vault: UUID()))
        #expect(service.revision != before)
    }

    @Test func onlyOneWindowTakesARequestUntilItIsFinished() async throws {
        let service = try await Harness(["A.md": "x\n"]).service
        let wanted = UUID()
        service.handle(response(vault: wanted))
        #expect(service.claimVaultToOpen(current: nil, isOpening: false) == wanted)
        // A second window asks before the first one has finished opening.
        #expect(service.claimVaultToOpen(current: nil, isOpening: false) == nil)
        #expect(service.vaultToOpen(current: nil, isOpening: false) == nil)
        service.finishOpening(wanted, opened: false)
        #expect(service.claimVaultToOpen(current: nil, isOpening: false) == nil)
    }

    @Test func aVaultThatOpenedIsReleasedAndTheNextOneIsClaimed() async throws {
        let service = try await Harness(["A.md": "x\n"]).service
        let first = UUID()
        let second = UUID()
        service.handle(response(vault: first))
        service.handle(response(vault: second))
        #expect(service.claimVaultToOpen(current: nil, isOpening: false) == first)
        service.finishOpening(first, opened: false)
        #expect(service.claimVaultToOpen(current: nil, isOpening: false) == second)
    }

    @Test func theWindowKeepsItsVaultUntilTheFailureOfItsActionIsConfirmed() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        let mine = harness.session
        harness.service.attach(mine)
        let next = UUID()
        harness.service.handle(response(vault: next))
        // The action fails (the task is not in the note): the error waits for the user.
        let failing = TaskNotificationResponse(
            kind: .action(.done), vaultID: mine.vault.id, taskID: "none", notePath: "Gone.md", line: 0,
            source: "- [ ] gone")
        await harness.service.perform(failing, in: mine)
        let failure = try #require(harness.service.failureToShow(in: mine))
        #expect(harness.service.vaultToOpen(current: mine, isOpening: false) == nil)
        let before = harness.service.revision
        harness.service.dismissActionFailure(failure.id)
        #expect(harness.service.revision != before)
        #expect(harness.service.vaultToOpen(current: mine, isOpening: false) == next)
    }

    @Test func theRequestedVaultIsReplayedWhenItIsAttached() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        let id = harness.session.vault.id
        harness.service.handle(response(vault: id))
        #expect(harness.service.requestedVaultID == id)
        harness.service.attach(harness.session)
        #expect(harness.service.requestedVaultID == nil)
        #expect(await eventually { harness.session.selection == "A.md" })
    }
}
