import AgentKit
import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The history after the vault (or the app) was closed and opened again: what the empty panel offers, the list, the
/// deletion and the encryption of what concerns a locked note. iOS and the Mac use the same model (docs/08, #377).
extension AgentPanelHistoryTests {
    /// Closes the window as the end of a vault does: the conversation is written, the session stops. The panel of
    /// the test outlives the window, so it also lets go of the conversation (the app drops the whole panel).
    func close(_ setup: Setup) {
        setup.panel.saveHistoryNow()
        setup.panel.newConversation()
        setup.panel.shutdown()
        setup.session.stop()
    }

    @Test func theLastConversationIsOfferedAfterTheVaultIsOpenedAgainAndGoesOn() async throws {
        let first = try await setup([[.text("First answer.")]])
        #expect(await ask(first, "Plan the garden"))
        close(first)

        let second = try await setup([[.text("Second answer.")]], history: first.history, folder: first.folder)
        defer { finish(second) }
        // Nothing is offered before the history is read, and nothing is shown without the person's choice.
        #expect(second.panel.latestConversation == nil)
        await second.panel.refreshHistory()
        let latest = try #require(second.panel.latestConversation)
        guard case .conversation(let title, _) = latest.content else {
            Issue.record("expected a readable conversation")
            return
        }
        #expect(title == "Plan the garden")
        #expect(second.panel.entries.isEmpty)

        #expect(second.panel.resumeLatestConversation() == .opened)
        #expect(
            second.panel.entries.map(\.kind) == [
                .user(text: "Plan the garden", note: nil, selectionCharacters: nil),
                .assistant(text: "First answer."),
            ])
        // Once it is on the screen there is nothing to offer, and it is the same file that goes on.
        #expect(second.panel.latestConversation == nil)
        #expect(await ask(second, "And the lawn"))
        let messages = try #require(second.provider.requests.last?.messages)
        #expect(messages.map(\.text).contains { $0.contains("Plan the garden") })
        #expect(files(second).count == 1)
    }

    @Test func nothingIsOfferedWithoutAHistoryOrWhileAConversationIsOnTheScreen() async throws {
        let setup = try await setup([[.text("Answer.")]])
        defer { finish(setup) }
        await setup.panel.refreshHistory()
        #expect(setup.panel.latestConversation == nil)
        #expect(setup.panel.resumeLatestConversation() == .unavailable)

        #expect(await ask(setup, "Question"))
        #expect(setup.panel.latestConversation == nil)
    }

    @Test func theNewestConversationIsTheOneOffered() async throws {
        let first = try await setup([[.text("A.")], [.text("B.")]])
        #expect(await ask(first, "Old question"))
        first.panel.newConversation()
        first.clock.advance(86_400)
        #expect(await ask(first, "New question"))
        close(first)

        let second = try await setup([], history: first.history, folder: first.folder)
        defer { finish(second) }
        await second.panel.refreshHistory()
        #expect(second.panel.historyItems.count == 2)
        #expect(second.panel.resumeLatestConversation() == .opened)
        #expect(second.panel.entries.first?.kind == .user(text: "New question", note: nil, selectionCharacters: nil))
    }

    @Test func aDeletedConversationIsGoneAfterTheVaultIsOpenedAgain() async throws {
        let first = try await setup([[.text("A.")], [.text("B.")]])
        #expect(await ask(first, "Old question"))
        first.panel.newConversation()
        first.clock.advance(86_400)
        #expect(await ask(first, "New question"))
        let newest = try #require(first.panel.conversation?.id)
        // The conversation on the screen is deleted from the list of the sheet as well.
        first.panel.deleteConversation(newest)
        #expect(first.panel.entries.isEmpty)
        close(first)

        let second = try await setup([], history: first.history, folder: first.folder)
        defer { finish(second) }
        let items = await listed(second)
        #expect(items.count == 1)
        #expect(items.first?.id != newest)
        #expect(second.panel.resumeLatestConversation() == .opened)
        #expect(second.panel.entries.first?.kind == .user(text: "Old question", note: nil, selectionCharacters: nil))
        second.panel.newConversation()
        second.panel.deleteAllConversations()
        #expect(await listed(second).isEmpty)
        #expect(second.panel.latestConversation == nil)
    }

    @Test func persistingWritesWhatIsOnTheScreenWithoutClosingThePanel() async throws {
        let setup = try await setup([[.text("Answer.")]])
        defer { finish(setup) }
        setup.panel.draft = "Question"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        setup.panel.persistHistory()
        #expect(files(setup).count == 1)
        #expect(!filesContaining("Question", below: setup.history).isEmpty)
        // The panel goes on: it was not shut down.
        #expect(await ask(setup, "Another question"))
    }

    @Test func aConversationAboutALockedNoteIsEncryptedAndOfferedOnlyWhileUnlocked() async throws {
        let first = try await setup([[.text("It says \(secret).")]], lock: true)
        #expect(await conversation(about: "Secret.md", first))
        first.panel.newConversation()
        try await first.session.lockNote("Secret.md")
        #expect(filesContaining(secret, below: first.history).isEmpty)
        close(first)

        let second = try await setup([[.text("More.")]], history: first.history, folder: first.folder)
        defer { finish(second) }
        #expect(second.session.locks.state == .locked)
        #expect(await listed(second).map(\.content) == [.locked])
        // Locked: nothing is offered, and the title of an encrypted conversation is never shown.
        #expect(second.panel.latestConversation == nil)
        #expect(second.panel.resumeLatestConversation() == .unavailable)
        #expect(second.panel.entries.isEmpty)

        try await second.session.locks.unlock(password: "pw")
        #expect(second.panel.latestConversation?.content == .locked)
        #expect(second.panel.resumeLatestConversation() == .opened)
        #expect(second.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })
        // It goes on encrypted, and the agent starts with nothing of what was said.
        second.note.path = nil
        #expect(await ask(second, "And more"))
        #expect(filesContaining("And more", below: second.history).isEmpty)
        #expect(files(second).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func aLockedConversationDoesNotHideTheReadableOneBehindIt() async throws {
        let first = try await setup([[.text("Public answer.")], [.text("It says \(secret).")]], lock: true)
        #expect(await ask(first, "Public question"))
        first.panel.newConversation()
        first.clock.advance(86_400)
        #expect(await conversation(about: "Secret.md", first))
        first.panel.newConversation()
        try await first.session.lockNote("Secret.md")
        close(first)

        let second = try await setup([], history: first.history, folder: first.folder)
        defer { finish(second) }
        #expect(await listed(second).count == 2)
        // The newest is encrypted and the notes are locked, so the readable one is offered.
        guard case .conversation(let title, _)? = second.panel.latestConversation?.content else {
            Issue.record("expected the readable conversation")
            return
        }
        #expect(title == "Public question")
    }
}
