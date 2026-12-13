import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A conversation that cannot be encrypted is never deleted without asking (docs/16, docs/08).
extension AgentPanelHistoryTests {
    /// What the question was and how often it was asked.
    @MainActor final class Asked {
        var counts: [Int] = []
    }

    private func answering(_ choice: HistoryLossChoice, _ asked: Asked, _ setup: Setup) {
        setup.session.confirmHistoryLoss = { count in
            asked.counts.append(count)
            return choice
        }
    }

    /// A vault with a conversation that holds the text of `Secret.md` and a history that cannot encrypt it.
    private func unencryptable() async throws -> Setup {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, withoutKey: true)
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        setup.panel.flushHistory()
        #expect(files(setup).count == 1)
        return setup
    }

    @Test func aFailedEncryptionAsksAndCancelingChangesNothing() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        let asked = Asked()
        answering(.cancel, asked, setup)
        let before = files(setup)
        let note = try fileBytes(setup.folder, "Secret.md")

        await #expect(throws: NoteLockFailure.cancelled) { try await setup.session.lockNote("Secret.md") }

        #expect(asked.counts == [1])
        #expect(try fileBytes(setup.folder, "Secret.md") == note)
        #expect(!setup.folder.exists("Secret.md.n62lock"))
        #expect(files(setup) == before, "the conversation stays as it was")
        #expect(!filesContaining(secret, below: setup.history).isEmpty)
        #expect(setup.panel.historyRemovals == 0)
    }

    @Test func aFailedEncryptionWithoutAnyoneToAskNeverDeletes() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        let before = files(setup)

        await #expect(throws: NoteLockFailure.cancelled) { try await setup.session.lockNote("Secret.md") }

        #expect(!setup.folder.exists("Secret.md.n62lock"))
        #expect(files(setup) == before)
        #expect(setup.panel.historyRemovals == 0)
    }

    @Test func agreeingDeletesTheConversationsAndProtectsTheNote() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        let asked = Asked()
        answering(.deleteAndProtect, asked, setup)

        try await setup.session.lockNote("Secret.md")

        #expect(asked.counts == [1])
        #expect(setup.folder.exists("Secret.md.n62lock") && !setup.folder.exists("Secret.md"))
        #expect(files(setup).isEmpty)
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(setup.panel.historyRemovals == 1)
    }

    @Test func aSuccessfulEncryptionDoesNotAsk() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        let asked = Asked()
        answering(.cancel, asked, setup)

        try await setup.session.lockNote("Secret.md")

        #expect(asked.counts.isEmpty)
        #expect(setup.folder.exists("Secret.md.n62lock"))
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func aNoteWithoutAConversationDoesNotAsk() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        let asked = Asked()
        answering(.cancel, asked, setup)

        try await setup.session.lockNote("Public.md")

        #expect(asked.counts.isEmpty)
        #expect(setup.folder.exists("Public.md.n62lock"))
        #expect(files(setup).count == 1)
    }

    @Test func theOpenConversationThatCannotBeEncryptedIsAskedAboutToo() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, withoutKey: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        let asked = Asked()
        answering(.cancel, asked, setup)

        await #expect(throws: NoteLockFailure.cancelled) { try await setup.session.lockNote("Secret.md") }
        #expect(asked.counts == [1])
        #expect(setup.folder.exists("Secret.md") && !setup.folder.exists("Secret.md.n62lock"))
        #expect(setup.panel.conversation?.isSealed == false, "the open conversation goes on as it was")
        #expect(setup.panel.historyRemovals == 0)
        // The refused protection is not remembered: the next save does not take the note for protected and does not
        // delete the conversation that cannot be encrypted.
        #expect(AgentHistoryStore.newlyProtected(for: setup.history).isEmpty)
        setup.panel.scheduleHistorySave()
        setup.panel.saveHistoryNow()
        setup.panel.applySettings()
        #expect(setup.panel.historyRemovals == 0)
        #expect(setup.panel.conversation?.isSealed == false)
        #expect(files(setup).count == 1)
        #expect(!filesContaining(secret, below: setup.history).isEmpty)

        answering(.deleteAndProtect, asked, setup)
        try await setup.session.lockNote("Secret.md")
        #expect(asked.counts == [1, 1])
        #expect(setup.folder.exists("Secret.md.n62lock"))
        #expect(filesContaining(secret, below: setup.history).isEmpty)
    }

    @Test func cancelingTheLockOfAFolderLeavesNoMarkAndKeepsAnOldOne() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, withoutKey: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Private/One.md", setup))
        setup.panel.newConversation()
        let asked = Asked()
        answering(.cancel, asked, setup)

        await #expect(throws: NoteLockFailure.cancelled) { _ = try await setup.session.lockFolder("Private") }

        #expect(asked.counts == [1])
        #expect(LockedFolderStorage(vaultRoot: setup.folder.url).paths().isEmpty, "no mark: new notes stay plain")
        #expect(setup.folder.exists("Private/One.md") && setup.folder.exists("Private/Deep/Two.md"))
        #expect(files(setup).count == 1)
    }

    @Test func theDialogAsksAndTheAnswerDecides() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        let dialog = LockFlowModel(session: setup.session, flow: .lock(path: "Secret.md", isFolder: false))
        let finished = Task { await dialog.perform() }
        #expect(await eventually { dialog.historyLoss == 1 })
        #expect(!dialog.historyLossMessage.isEmpty)
        dialog.answerHistoryLoss(.cancel)
        #expect(await finished.value, "the dialog closes: nothing was changed")
        #expect(dialog.historyLoss == nil && dialog.error == nil)
        #expect(setup.folder.exists("Secret.md") && !setup.folder.exists("Secret.md.n62lock"))

        let again = LockFlowModel(session: setup.session, flow: .lock(path: "Secret.md", isFolder: false))
        let second = Task { await again.perform() }
        #expect(await eventually { again.historyLoss == 1 })
        again.answerHistoryLoss(.deleteAndProtect)
        #expect(await second.value)
        #expect(setup.folder.exists("Secret.md.n62lock") && files(setup).isEmpty)
        #expect(setup.session.confirmHistoryLoss == nil, "the dialog takes its question away when it is over")
    }

    @Test func aRefusedProtectionIsNotRemembered() async throws {
        let setup = try await unencryptable()
        defer { finish(setup) }
        answering(.cancel, Asked(), setup)

        await #expect(throws: NoteLockFailure.cancelled) { try await setup.session.lockNote("Secret.md") }

        #expect(AgentHistoryStore.newlyProtected(for: setup.history).isEmpty)
    }

    @Test func theRecoveryKeyOfTheSetUpIsShownWhenThePersonRefusesTheProtection() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], withoutKey: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        let dialog = LockFlowModel(session: setup.session, flow: .lock(path: "Secret.md", isFolder: false))
        #expect(dialog.needsSetUp)
        dialog.password = "pw"
        dialog.repeated = "pw"
        dialog.withRecovery = true

        let finished = Task { await dialog.perform() }
        #expect(await eventually { dialog.historyLoss == 1 })
        #expect(dialog.recovery != nil, "the key exists while the question is open; the views ask first")
        dialog.answerHistoryLoss(.cancel)

        #expect(await finished.value == false, "the dialog stays to show the recovery key")
        #expect(dialog.recovery?.words.count == 24)
        #expect(dialog.password.isEmpty)
        #expect(setup.folder.exists("Secret.md") && !setup.folder.exists("Secret.md.n62lock"))
    }

    @Test func nothingIsRegisteredAsProtectedWhileThePersonDecides() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true, withoutKey: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        let during = Observed()
        setup.session.confirmHistoryLoss = { [panel = setup.panel, history = setup.history] _ in
            // The question is open: the conversation is saved meanwhile (as an autosave would).
            panel.scheduleHistorySave()
            panel.saveHistoryNow()
            panel.applySettings()
            during.registered = AgentHistoryStore.newlyProtected(for: history)
            during.removals = panel.historyRemovals
            during.sealed = panel.conversation?.isSealed
            return .cancel
        }

        await #expect(throws: NoteLockFailure.cancelled) { try await setup.session.lockNote("Secret.md") }

        #expect(during.registered?.isEmpty == true)
        #expect(during.removals == 0)
        #expect(during.sealed == false)
        #expect(files(setup).count == 1)
        #expect(setup.panel.conversation?.isSealed == false)
    }

    @Test func agreeingAfterTheSetUpShowsTheRecoveryKeyAndProtects() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], withoutKey: true)
        defer { finish(setup) }
        #expect(await conversation(about: "Secret.md", setup))
        setup.panel.newConversation()
        let dialog = LockFlowModel(session: setup.session, flow: .lock(path: "Secret.md", isFolder: false))
        dialog.password = "pw"
        dialog.repeated = "pw"

        let finished = Task { await dialog.perform() }
        #expect(await eventually { dialog.historyLoss == 1 })
        dialog.answerHistoryLoss(.deleteAndProtect)

        #expect(await finished.value == false)
        #expect(dialog.recovery?.words.count == 24)
        #expect(setup.folder.exists("Secret.md.n62lock") && files(setup).isEmpty)
    }

    /// What the question saw.
    @MainActor final class Observed {
        var registered: Set<String>?
        var removals: Int?
        var sealed: Bool?
    }
}
