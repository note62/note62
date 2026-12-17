import AgentKit
import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The conversations that held a note protected later (docs/16), and what two windows do about them.
extension AgentPanelHistoryTests {
    // MARK: Notes protected later

    func conversation(
        about note: String, _ setup: Setup, answer: String = "", question: String = "Tell me about this note"
    ) async -> Bool {
        setup.note.path = note
        return await ask(setup, question)
    }

    @Test func aConversationThatHeldANoteProtectedLaterIsEncryptedAndShowsNoTitle() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        #expect(!filesContaining(secret, below: setup.history).isEmpty)
        let written = try firstHeader(setup).updatedAt
        setup.panel.newConversation()
        setup.clock.advance(5 * 86_400)

        try await setup.session.lockNote("Secret.md")

        // Nothing readable is left on the disk, neither the answer nor the title nor the name of the note.
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(filesContaining("Tell me about this note", below: setup.history).isEmpty)
        #expect(filesContaining("Secret.md", below: setup.history).isEmpty)
        #expect(files(setup).count == 1)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
        let items = await listed(setup)
        #expect(items.map(\.content) == [.locked])
        // The lock does not make it newer, so the time it is kept does not start again.
        #expect(items.first?.date == written)
    }

    @Test func aLockedConversationOpensOnlyWhileUnlockedAndTheAgentStartsAnew() async throws {
        let setup = try await setup([[.text("It says \(secret).")], [.text("More.")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        let id = try #require(await listed(setup).first?.id)

        #expect(setup.session.locks.state == .locked)
        #expect(setup.panel.openConversation(id) == .needsUnlock)
        #expect(setup.panel.entries.isEmpty)

        try await setup.session.locks.unlock(password: "pw")
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })
        #expect(setup.panel.entries.last?.kind == .notice(.freshAgentContext))
        // Going on with it writes it encrypted again, and the agent gets nothing of what was said before.
        setup.note.path = nil
        #expect(await ask(setup, "And more"))
        let request = try #require(setup.provider.requests.last)
        #expect(request.messages.count == 1)
        #expect(!request.messages.map(\.text).joined().contains(secret))
        #expect(!request.messages.map(\.text).joined().contains("Tell me about this note"))
        // Not even when the person switches to another agent.
        setup.panel.selectBackend(.onDevice)
        #expect(!setup.panel.handoff.contains { $0.text.contains(secret) })
        #expect(filesContaining("And more", below: setup.history).isEmpty)
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).count == 1)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    /// A conversation that is open when its note is protected goes on without anything the agent held of it: no live
    /// session, no history for the next message, nothing handed over when the person switches the agent.
    @Test func sealingTheOpenConversationEndsWhatTheAgentHolds() async throws {
        let setup = try await setup([[.text("It says \(secret).")], [.text("More.")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        #expect(setup.panel.built != nil)

        try await setup.session.lockNote("Secret.md")

        #expect(setup.panel.built == nil)
        #expect(setup.panel.entries.last?.kind == .notice(.freshAgentContext))
        setup.note.path = nil
        #expect(await ask(setup, "And more"))
        let request = try #require(setup.provider.requests.last)
        #expect(request.messages.count == 1)
        #expect(!request.messages.map(\.text).joined().contains(secret))
        setup.panel.selectBackend(.onDevice)
        #expect(!setup.panel.handoff.contains { $0.text.contains(secret) || $0.text.contains("Tell me about") })
        #expect(filesContaining(secret, below: setup.history).isEmpty)
    }

    /// The same when the note was attached to the message and was protected before the agent answered anything.
    @Test func aNoteProtectedBeforeTheFirstAnswerNeverReachesTheNextTurn() async throws {
        let setup = try await setup([[.text("Fine.")], [.text("More.")]], lock: true)
        defer { finish(setup) }
        setup.note.path = "Secret.md"
        setup.panel.draft = "Tell me about this note"
        setup.panel.send()
        try await setup.session.lockNote("Secret.md")
        #expect(await eventually { !setup.panel.isRunning })
        setup.note.path = nil
        #expect(await ask(setup, "And more"))
        let request = try #require(setup.provider.requests.last)
        #expect(!request.messages.map(\.text).joined().contains("Tell me about this note"))
        setup.panel.selectBackend(.onDevice)
        #expect(!setup.panel.handoff.contains { $0.text.contains("Tell me about this note") })
    }

    @Test func aNoteProtectedAfterTheQuestionEndsTheConversationBeforeTheAgentAnswered() async throws {
        let setup = try await setup([[.text("Fine.")]], lock: true)
        defer { finish(setup) }
        // The question is in the transcript, the agent has not said anything yet (no excluded folders are known).
        setup.panel.noteTranscriptStart(.user(text: "Question", note: nil, selectionCharacters: nil))
        #expect(setup.panel.transcriptExcluded == nil)
        setup.protectedPaths.override = ["Public.md" + Vault.lockedSuffix]
        #expect(setup.panel.endStaleTranscript())
    }

    @Test func lockingAllNotesClosesTheOpenLockedConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        try await setup.session.locks.unlock(password: "pw")
        let id = try #require(await listed(setup).first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(!setup.panel.entries.isEmpty)

        #expect(setup.session.lockNotes())
        setup.panel.applySettings()
        // It is gone from the memory of the panel and from the screen.
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.conversation == nil)
    }

    @Test func protectingAnUnrelatedNoteLeavesTheConversationAlone() async throws {
        let setup = try await setup([[.text("Nothing special.")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Public.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json") })
        guard case .conversation? = await listed(setup).first?.content else {
            Issue.record("expected a readable conversation")
            return
        }
    }

    @Test func protectingAFolderEncryptsTheConversationsThatHeldItsNotes() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Private/Deep/Two.md", setup))
        setup.panel.newConversation()
        _ = try await setup.session.lockFolder("Private")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func removingTheProtectionDoesNotDecryptTheConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        try await setup.session.locks.unlock(password: "pw")
        try await setup.session.unlockNotePermanently("Secret.md.n62lock")
        #expect(await listed(setup).map(\.content) == [.locked])
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        // It can be deleted as any other.
        setup.panel.deleteConversation(try #require(setup.panel.historyItems.first?.id))
        #expect(files(setup).isEmpty)
    }

    @Test func aNoteThatWasMovedStillCountsForTheConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        let rename = try #require(setup.session.renameModel(for: "Secret.md"))
        rename.name = "Moved"
        await rename.submit()
        await rename.confirm()
        #expect(FileManager.default.fileExists(atPath: setup.folder.url.appendingPathComponent("Moved.md").path))
        // The evidence follows the note (the header is the only place it is kept).
        #expect(try #require(try firstHeader(setup).evidence).paths == ["Moved.md"])

        try await setup.session.lockNote("Moved.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func aNoteThatCannotBeFoundAnymoreMakesTheConversationFailClosed() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        // Moved outside the app: the evidence names a note that is not there.
        try FileManager.default.moveItem(
            at: setup.folder.url.appendingPathComponent("Secret.md"),
            to: setup.folder.url.appendingPathComponent("Elsewhere.md"))
        try await setup.session.lockNote("Public.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    // MARK: Protection that has no hook

    @Test func aNoteProtectedBySomethingElseIsFoundByLookingAtTheHistory() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, hooks: false)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        // No hook ran: the conversation is still plain until the panel looks.
        #expect(!filesContaining(secret, below: setup.history).isEmpty)
        setup.panel.applySettings()
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    /// A note that was protected, unprotected, read by the agent and protected again (by a synchronization or the
    /// command line) is protected anew.
    @Test func aNoteProtectedAgainAfterTheAgentReadItIsFound() async throws {
        let setup = try await setup([[.text("One.")], [.text("It says \(secret).")]], lock: true, hooks: false)
        defer { finish(setup) }
        try await setup.session.lockNote("Secret.md")
        // The conversation begins while the note is protected.
        setup.note.path = nil
        #expect(await ask(setup, "Hello"))
        try await setup.session.locks.unlock(password: "pw")
        try await setup.session.unlockNotePermanently("Secret.md.n62lock")
        setup.panel.applySettings()
        #expect(await conversation(about: "Secret.md", setup, question: "What does it say?"))
        setup.panel.newConversation()
        #expect(!filesContaining(secret, below: setup.history).isEmpty)

        try await setup.session.lockNote("Secret.md")
        setup.panel.applySettings()
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func aConversationThatCannotBeEncryptedIsRemovedAndThePersonIsTold() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], hooks: false)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        // A file of a newer version, which this version cannot read, is never removed.
        let future = setup.history.appendingPathComponent("\(UUID()).json")
        try Data("{\"version\":99,\"text\":\"\(secret)\"}".utf8).write(to: future)
        // The note is protected and there are no keys on this device: the conversation cannot be encrypted.
        setup.protectedPaths.override = ["Secret.md.n62lock"]
        setup.panel.applySettings()

        #expect(files(setup).count == 1)
        #expect(files(setup).first == future.lastPathComponent)
        #expect(setup.panel.historyRemovals == 1)
        setup.panel.acknowledgeHistoryRemovals()
        #expect(setup.panel.historyRemovals == 0)
    }

    /// What an ACP agent read through a location relative to the vault counts: the conversation is encrypted when the note
    /// is locked later.
    @Test func aNoteReadThroughARelativeLocationIsEncryptedWhenItIsLockedLater() async throws {
        let setup = try await setup([[.text("Nothing yet.")]], lock: true)
        defer { finish(setup) }
        // What the session finds protected while it scans the vault arrives at its own pace and would end the conversation
        // before the evidence is recorded: pinned, the sealing still gets the note being locked from the hook.
        setup.protectedPaths.override = []
        #expect(await ask(setup, "Hello"))
        var card = AgentToolCard(id: "t", title: "Read", kind: .read, status: .completed, detail: nil, paths: [])
        card.locations = ["Secret.md"]
        let step = setup.panel.refreshedStep(
            of: card, known: nil, wasUnsafe: false, visibility: setup.panel.stepVisibility())
        let touched = setup.panel.evidence(of: card, input: nil, step: step)
        #expect(touched.named == ["Secret.md"])
        // The text and the evidence come together, as they do when the agent reads the note.
        setup.panel.recordEvidence(touched.named)
        setup.panel.append(.assistant(text: "It says \(secret)."))
        setup.panel.newConversation()
        // Written (the lock comes later than the write): the file holds the text and names the note.
        setup.panel.flushHistory()
        #expect(!filesContaining(secret, below: setup.history).isEmpty)

        try await setup.session.lockNote("Secret.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    // MARK: Shown for reading only

    @Test func aConversationShownForReadingOnlyLeavesTheScreenWhenItsNoteIsProtected() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        // The excluded folders differ from the ones it was saved with: it is only shown.
        setup.settings.addExcludedFolder("Elsewhere")
        setup.panel.applySettings()
        let id = try #require(await listed(setup).first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.viewingOnly)
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })

        try await setup.session.lockNote("Secret.md")
        #expect(setup.panel.entries.isEmpty)
        #expect(!setup.panel.viewingOnly)
        #expect(filesContaining(secret, below: setup.history).isEmpty)
    }

    /// A quick action leaves a conversation that is only shown first: it neither adds to its transcript nor carries its
    /// (decrypted) messages into the new, readable record.
    @Test func aQuickActionLeavesAnEncryptedConversationShownForReadingOnly() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, onDevice: "# Public\n\nfixed\n")
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        try await setup.session.locks.unlock(password: "pw")
        setup.settings.addExcludedFolder("Elsewhere")
        setup.panel.applySettings()
        let id = try #require(await listed(setup).first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.viewingOnly)

        setup.note.path = "Public.md"
        setup.panel.runQuickAction(.fixSpelling, on: .note)
        #expect(!setup.panel.viewingOnly)
        #expect(!setup.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })
        #expect(await eventually { !setup.panel.isRunning })
        setup.panel.saveHistoryNow()
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(filesContaining("Tell me about this note", below: setup.history).isEmpty)
    }

    /// Whatever adds to a transcript that is only shown leaves it first (one place: `append`).
    @Test func nothingIsAddedToAConversationShownForReadingOnly() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Public.md", setup))
        setup.panel.newConversation()
        setup.settings.addExcludedFolder("Elsewhere")
        setup.panel.applySettings()
        let id = try #require(await listed(setup).first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.viewingOnly)
        setup.panel.append(.notice(.noteNotSaved))
        #expect(!setup.panel.viewingOnly)
        #expect(setup.panel.entries.count == 1)
    }

    // MARK: Two windows

    @Test func aWindowDoesNotWriteAConversationAnotherWindowEncrypted() async throws {
        let first = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(first) }
        #expect(await conversation(about: "Secret.md", first))
        // The second window has the same conversation open (it was shown there before it was encrypted).
        let second = try await setup(
            [[.text("Later.")]], hooks: false, history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        // It has not learned of the protection (its own session finds out by watching the folder, which is a matter of
        // timing): pinned before anything is locked, so the test always takes the order that is meant. The order in which
        // it has learned is the next test.
        second.protectedPaths.override = []
        // Its notes are unlocked before anything happens, so the encrypted conversation can go on there (a locked window
        // closes it, which is the next test).
        try await second.session.locks.unlock(password: "pw")
        let id = try #require(await listed(second).first?.id ?? (try firstHeader(first)).id)
        first.panel.newConversation()
        #expect(second.panel.openConversation(id) == .opened)

        try await first.session.lockNote("Secret.md")
        #expect(filesContaining(secret, below: first.history).isEmpty)

        // The second window goes on, and its panel does not write the readable text back.
        second.note.path = nil
        #expect(await ask(second, "Still there?"))
        // The window dropped what its agent held of the conversation when it saw the other window had encrypted it.
        #expect(second.panel.entries.contains { $0.kind == .notice(.freshAgentContext) })
        second.panel.newConversation()
        second.panel.flushHistory()
        // The conversation stays encrypted, and what was said in it afterwards is in the encrypted file (not lost).
        #expect(files(first) == ["\(id).json.n62lock"])
        #expect(filesContaining("Still there?", below: first.history).isEmpty)
        let opened = try second.session.locks.currentSession?.decrypt(try store(first).readLocked(id))
        #expect(String(bytes: try #require(opened), encoding: .utf8)?.contains("Still there?") == true)
        // The agent of the second window got nothing of what was said before the sealing.
        let sent = try #require(second.provider.requests.last).messages.map(\.text).joined()
        #expect(!sent.contains(secret))
        #expect(!sent.contains("Tell me about this note"))
    }

    /// The other order: the second window learns of the protection before its next message. Its window is locked, so the
    /// encrypted conversation cannot go on there (`closeLockedConversationIfLocked`): it is closed, and the message starts
    /// a new conversation, which is readable and holds no protected note. An unlocked window goes on encrypted.
    @Test func aWindowThatKnowsOfTheProtectionStartsANewConversationAndKeepsTheOldOneEncrypted() async throws {
        let first = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(first) }
        #expect(await conversation(about: "Secret.md", first))
        let second = try await setup(
            [[.text("Later.")]], hooks: false, history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        let id = try #require(await listed(second).first?.id ?? (try firstHeader(first)).id)
        first.panel.newConversation()
        #expect(second.panel.openConversation(id) == .opened)
        try await first.session.lockNote("Secret.md")
        second.protectedPaths.override = ["Secret.md" + Vault.lockedSuffix]
        second.note.path = nil
        #expect(await ask(second, "Still there?"))
        second.panel.newConversation()
        second.panel.flushHistory()

        #expect(filesContaining(secret, below: first.history).isEmpty)
        #expect(files(first).contains("\(id).json.n62lock"))
        #expect(!files(first).contains("\(id).json"))
        #expect(filesContaining("Tell me about this note", below: first.history).isEmpty)
        // The readable file with the new message is another conversation, with no evidence of any note.
        let readable = try #require(
            filesContaining("Still there?", below: first.history).first { $0.hasSuffix(".json") })
        let name = URL(fileURLWithPath: readable).lastPathComponent
        #expect(name.hasSuffix(".json") && !name.contains("\(id)"))
        let other = try #require(UUID(uuidString: String(name.dropLast(5))))
        let header = try #require(store(first).plainHeader(other))
        #expect(header.evidence?.paths.isEmpty == true)
        let sent = try #require(second.provider.requests.last).messages.map(\.text).joined()
        #expect(!sent.contains(secret))
        #expect(!sent.contains("Tell me about this note"))
    }

    /// The evidence a window holds that is not on the disk yet is as good as any: another window protecting the note
    /// finds only the headers on the disk, so the window itself checks before it writes the conversation readable.
    @Test func aWindowWithNewerEvidenceThanTheDiskWritesEncryptedWhenAnotherWindowProtectedTheNote() async throws {
        let first = try await setup([[.text("Nothing yet.")]], lock: true)
        defer { finish(first) }
        let second = try await setup(
            [[.text("Hello.")]], hooks: false, history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.protectedPaths.override = []
        second.note.path = nil
        #expect(await ask(second, "Hello"))
        // What the agent reads next is in the conversation of the second window, but not on the disk yet.
        second.panel.recordEvidence(["Secret.md"])
        second.panel.append(.assistant(text: "It says \(secret)."))

        try await first.session.lockNote("Secret.md")
        second.panel.saveHistoryNow()

        #expect(filesContaining(secret, below: first.history).isEmpty)
        #expect(files(first).allSatisfy { $0.hasSuffix(".json.n62lock") })
        #expect(files(first).count == 1)
    }

    /// The same window, before its next message: it drops what its agent holds and writes the conversation encrypted.
    @Test func aWindowWithNewerEvidenceThanTheDiskDropsItsContextBeforeTheNextMessage() async throws {
        let first = try await setup([[.text("Nothing yet.")]], lock: true)
        defer { finish(first) }
        let second = try await setup(
            [[.text("Hello.")]], hooks: false, history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.protectedPaths.override = []
        second.note.path = nil
        #expect(await ask(second, "Hello"))
        second.panel.recordEvidence(["Secret.md"])
        second.panel.append(.assistant(text: "It says \(secret)."))
        try await first.session.lockNote("Secret.md")

        second.panel.adoptSealingByAnotherWindow()
        #expect(second.panel.entries.contains { $0.kind == .notice(.freshAgentContext) })
        #expect(second.panel.conversation?.isSealed == true)
        #expect(filesContaining(secret, below: first.history).isEmpty)
    }

    /// The save that the window does by itself (two seconds after a change) can come at any point of what the other window
    /// does: before it protects the note, while it does, or after. Whatever the order, nothing readable is left and the
    /// window drops what its agent holds. (A save that came in the middle of the protection was the suspect of #740.)
    @Test func aSaveOfTheWindowAtAnyPointOfTheProtectionLeavesNothingReadableAndDropsTheContext() async throws {
        for saveBefore in [true, false] {
            let first = try await setup([[.text("Nothing yet.")]], lock: true)
            defer { finish(first) }
            let second = try await setup(
                [[.text("Hello.")]], hooks: false, history: first.history, folder: first.folder)
            defer {
                second.panel.shutdown()
                second.session.stop()
            }
            second.protectedPaths.override = []
            second.note.path = nil
            #expect(await ask(second, "Hello"))
            second.panel.recordEvidence(["Secret.md"])
            second.panel.append(.assistant(text: "It says \(secret)."))
            if saveBefore { second.panel.saveHistoryNow() }
            try await first.session.lockNote("Secret.md")
            if !saveBefore { second.panel.saveHistoryNow() }

            second.panel.adoptSealingByAnotherWindow()
            second.panel.saveHistoryNow()
            #expect(second.panel.entries.contains { $0.kind == .notice(.freshAgentContext) })
            #expect(second.panel.conversation?.isSealed == true)
            #expect(filesContaining(secret, below: first.history).isEmpty)
            #expect(files(first).allSatisfy { $0.hasSuffix(".json.n62lock") })
        }
    }

    /// Every window over the same folder shares one queue, whatever way the folder is spelled.
    @Test func windowsOverTheSameFolderShareTheQueueOfTheHistory() async throws {
        let setup = try await setup([[.text("x")]])
        defer { finish(setup) }
        let spelled = setup.history.appendingPathComponent("..").appendingPathComponent(setup.history.lastPathComponent)
        let other = try await self.setup([[.text("y")]], history: spelled, folder: setup.folder)
        defer {
            other.panel.shutdown()
            other.session.stop()
        }
        #expect(setup.panel.historyQueue === other.panel.historyQueue)
        #expect(AgentHistoryStore.queue(for: setup.history) !== AgentHistoryStore.queue(for: setup.folder.url))
    }

    /// A save in one window right behind the sealing in another never brings the readable file back.
    @Test func aSaveRightBehindTheSealingOfAnotherWindowLeavesNothingReadable() async throws {
        for _ in 0..<5 {
            let first = try await setup([[.text("It says \(secret).")]], lock: true)
            defer { finish(first) }
            #expect(await conversation(about: "Secret.md", first))
            let second = try await setup(
                [[.text("Later.")]], hooks: false, history: first.history, folder: first.folder)
            defer {
                second.panel.shutdown()
                second.session.stop()
            }
            let id = try #require(try firstHeader(first).id)
            first.panel.newConversation()
            #expect(second.panel.openConversation(id) == .opened)
            second.note.path = nil
            second.panel.draft = "Another question"
            second.panel.send()
            try await first.session.lockNote("Secret.md")
            second.panel.saveConversation()
            second.panel.flushHistory()
            #expect(await eventually { !second.panel.isRunning })
            second.panel.saveHistoryNow()
            #expect(filesContaining(secret, below: first.history).isEmpty)
        }
    }
}
