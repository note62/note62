import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// What shortcuts left while the device was locked (docs/10): written once, by the rules of the intents, never lost.
@MainActor
@Suite struct IntentRecordIntakeTests {
    @MainActor
    private struct Setup {
        let vault: TempFolder
        let group: TempFolder
        let session: VaultSession
        let mailbox: IntentRecordMailbox
        let intake: IntentRecordIntake

        init(_ prepare: (TempFolder) throws -> Void = { _ in }) async throws {
            vault = try TempFolder()
            group = try TempFolder()
            try prepare(vault)
            session = try await makeIndexedSession(vault)
            mailbox = IntentRecordMailbox(directory: group.url.appending(path: IntentRecord.folderName))
            intake = IntentRecordIntake(mailbox: mailbox)
        }

        @discardableResult
        func leave(
            _ kind: IntentRecord.Kind, _ text: String, vault: UUID? = nil
        ) throws -> IntentRecordMailbox.Entry {
            try mailbox.submit(IntentRecord(vaultID: vault ?? session.vault.id, kind: kind, text: text))
        }

        /// The Inbox is protected and the vault locked again.
        func protectInbox() async throws {
            _ = try await session.locks.setUp(password: "pw", withRecovery: false)
            _ = try await session.lockFolder("Inbox")
            session.locks.lock()
        }

        /// A run of an app that ended after it wrote a note and before it marked the record.
        func drainEndingAfterTheWrite() async {
            let mailbox = mailbox
            let ending = IntentRecordIntake(mailbox: mailbox) {
                try? mailbox.clearDone($0)
                throw CocoaError(.userCancelled)
            }
            _ = await ending.drain(into: session)
        }

        func files() throws -> [String] {
            let inbox = vault.url.appending(path: "Inbox").path
            return try FileManager.default.contentsOfDirectory(atPath: inbox).sorted()
        }

        func tasks() throws -> [String] {
            try session.vault.readNote(at: "Inbox/Tasks.md").split(separator: "\n").map(String.init)
                .filter { $0.hasPrefix("- [") }
        }
    }

    @Test func aTextAndATaskAreWrittenOnceAndTheirRecordsDeleted() async throws {
        let setup = try await Setup()
        defer { setup.session.stop() }
        try setup.leave(.inbox, "Idea\nmore")
        try setup.leave(.task, "- [ ] call @2026-12-24")
        #expect(setup.intake.waitingVaults == [setup.session.vault.id])
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 2, kept: 0))
        #expect(await setup.intake.drain(into: setup.session) == .init())
        #expect(try setup.files() == ["Idea.md", "Tasks.md"])
        #expect(try setup.tasks() == ["- [ ] call @2026-12-24"])
        #expect(setup.mailbox.pending().isEmpty && setup.intake.waitingVaults.isEmpty)
    }

    @Test func aRunThatEndedRightAfterTheWriteDoesNotWriteTwice() async throws {
        let setup = try await Setup { try $0.write("Inbox/Tasks.md", "- [ ] call\n") }
        defer { setup.session.stop() }
        // The app ended between the write and the mark (the note), or the deletion of the record (the task).
        let note = try setup.leave(.inbox, "Idea")
        try await setup.session.intentAddToInbox("Idea", id: try #require(UUID(uuidString: note.id)))
        let task = try setup.leave(.task, "- [ ] call")
        try setup.mailbox.markDone(task, note: "1")
        try await setup.session.intentAddTask("call")
        _ = await setup.intake.drain(into: setup.session)
        #expect(try setup.files() == ["Idea.md", "Tasks.md"])
        #expect(try setup.tasks() == ["- [ ] call", "- [ ] call"])
        #expect(setup.mailbox.pending().isEmpty)
    }

    /// The stable ID of an encrypted note is not in the index, so the note is found by what the record says about it.
    @Test func aRunThatEndedRightAfterTheWriteIntoALockedInboxDoesNotWriteTwice() async throws {
        let setup = try await Setup { try $0.write("Inbox/a.md", "a\n") }
        defer { setup.session.stop() }
        try await setup.protectInbox()
        try setup.leave(.inbox, "Idea")
        try setup.leave(.inbox, "Idea")
        await setup.drainEndingAfterTheWrite()
        let written = try setup.files()
        #expect(written == ["Idea 2.md.n62lock", "Idea.md.n62lock", "a.md.n62lock"])
        #expect(setup.mailbox.pending().count == 2)
        #expect(await setup.intake.drain(into: setup.session).kept == 0)
        #expect(try setup.files() == written)
        #expect(setup.mailbox.pending().isEmpty && setup.session.locks.state == .locked)
    }

    /// The app ended before the write and somebody else took the name, even with the same text.
    @Test func aFileOfSomebodyElseWithThePlannedNameSwallowsNoNote() async throws {
        let setup = try await Setup { try $0.write("Inbox/a.md", "a\n") }
        defer { setup.session.stop() }
        try await setup.protectInbox()
        try setup.leave(.inbox, "Idea")
        await setup.drainEndingAfterTheWrite()
        try FileManager.default.removeItem(at: setup.vault.url.appending(path: "Inbox/Idea.md.n62lock"))
        #expect(try await setup.session.intentAddToInbox("Idea") == "Inbox/Idea.md.n62lock")
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 1, kept: 0))
        #expect(try setup.files() == ["Idea 2.md.n62lock", "Idea.md.n62lock", "a.md.n62lock"])
    }

    @Test func aPlannedFileThatCannotBeReadKeepsTheRecord() async throws {
        let setup = try await Setup { try $0.write("Inbox/a.md", "a\n") }
        defer { setup.session.stop() }
        try await setup.protectInbox()
        try setup.leave(.inbox, "Idea")
        await setup.drainEndingAfterTheWrite()
        let written = try setup.files()
        let file = setup.vault.url.appending(path: "Inbox/Idea.md.n62lock").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 1))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        #expect(await setup.intake.drain(into: setup.session).kept == 0)
        #expect(try setup.files() == written)
    }

    @Test func nothingIsWrittenWhenTheRecordCannotRememberIt() async throws {
        let setup = try await Setup()
        defer { setup.session.stop() }
        try setup.leave(.inbox, "Idea")
        let mailbox = setup.mailbox.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: mailbox)
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 1))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mailbox)
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 1, kept: 0))
        #expect(try setup.files() == ["Idea.md"])
    }

    @Test func aMarkWithoutTheLineMeansItWasNotWritten() async throws {
        let setup = try await Setup { try $0.write("Inbox/Tasks.md", "- [ ] call\n") }
        defer { setup.session.stop() }
        try setup.mailbox.markDone(try setup.leave(.task, "- [ ] call"), note: "1")
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        #expect(try setup.tasks().count == 2)
    }

    /// The same line is there already; a run that could not read the note must not take it for its own later.
    @Test func aNoteThatCouldNotBeReadLosesNoTask() async throws {
        let setup = try await Setup { try $0.write("Inbox/Tasks.md", "- [ ] call\n") }
        defer { setup.session.stop() }
        let file = setup.vault.url.appending(path: "Inbox/Tasks.md").path
        try setup.leave(.task, "- [ ] call")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 1))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 1, kept: 0))
        #expect(try setup.tasks().count == 2)
    }

    @Test func aProtectedInboxTakesNoPlainTextAndTheRecordStays() async throws {
        let setup = try await Setup {
            try $0.write("Inbox/a.md", "a\n")
            try LockedFolderStorage(vaultRoot: $0.url).mark("Inbox")
        }
        defer { setup.session.stop() }
        try setup.leave(.inbox, "Idea")
        try setup.leave(.task, "- [ ] call")
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 2))
        #expect(try setup.files() == ["a.md"])
        #expect(setup.mailbox.pending().count == 2)
    }

    @Test func twoSameTasksThatCouldNotBeWrittenAreBothWrittenLater() async throws {
        let setup = try await Setup {
            try $0.write("Inbox/a.md", "a\n")
            try LockedFolderStorage(vaultRoot: $0.url).mark("Inbox")
        }
        defer { setup.session.stop() }
        try setup.leave(.task, "- [ ] call")
        try setup.leave(.task, "- [ ] call")
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 2))
        try LockedFolderStorage(vaultRoot: setup.vault.url).unmark("Inbox")
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 2, kept: 0))
        #expect(try setup.tasks() == ["- [ ] call", "- [ ] call"])
    }

    @Test func aRecordOfAnotherVaultWaitsAndABrokenOneIsPutAside() async throws {
        let setup = try await Setup()
        defer { setup.session.stop() }
        try setup.leave(.inbox, "Idea", vault: UUID())
        try setup.group.write(IntentRecord.folderName + "/broken.json", "{")
        #expect(await setup.intake.drain(into: setup.session) == .init(written: 0, kept: 1))
        #expect(setup.mailbox.pending().count == 1)
        #expect(setup.group.exists(IntentRecord.folderName + "/rejected/broken.json"))
        #expect(!setup.vault.exists("Inbox"))
    }

    @Test func onlyAVaultThatCannotBeReadIsBlamedOnTheLockedDevice() {
        for failure in [NoteIntentFailure.noVault, .indexNotReady, .failed] {
            #expect(failure.onDevice(locked: true) == .deviceLocked && failure.onDevice(locked: false) == failure)
        }
        for failure in [NoteIntentFailure.locked, .empty, .noteGone, .protectionUnclear, .notSaved] {
            #expect(failure.onDevice(locked: true) == failure)
        }
    }
}
