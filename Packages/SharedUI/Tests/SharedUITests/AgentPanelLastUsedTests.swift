import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The start of the panel (docs/08, "Start panelu"): without an agent set up nothing asks for a key, with one the panel
/// opens with the agent and the conversation of the last time, and nothing is sent.
@MainActor
@Suite struct AgentPanelLastUsedTests {
    private let base = AgentPanelHistoryTests()

    @Test func withoutAnAgentThePanelAsksToSetOneUpAndRestoresNothing() async throws {
        let setup = try await base.setup([[.text("Never")]])
        defer { base.finish(setup) }
        await setup.settings.removeKey()
        #expect(!setup.panel.hasConfiguredAgent)
        #expect(setup.panel.availability == .noAgent)
        #expect(await setup.panel.restoreLastUsed() == false)
        #expect(setup.panel.entries.isEmpty)
    }

    @Test func withoutAnAgentThePanelHasNoModelAndNoConnectedState() async throws {
        let setup = try await base.setup([[.text("Never")]])
        defer { base.finish(setup) }
        // An agent that is set up but not started is not named, and its model is not offered (#902).
        #expect(!setup.panel.showsAgentIdentity)
        #expect(!setup.panel.offersModelChoice)
        // Once it runs the header names it and the model is offered.
        setup.panel.startConversation(with: .provider(.anthropic))
        #expect(setup.panel.showsAgentIdentity)
        #expect(setup.panel.offersModelChoice)
        await setup.settings.removeKey()
        #expect(!setup.panel.hasConfiguredAgent)
        #expect(!setup.panel.showsAgentIdentity)
        #expect(!setup.panel.offersModelChoice)
        #expect(!setup.panel.canSend)
    }

    @Test func anAgentThatIsSetUpMakesThePanelReady() async throws {
        let setup = try await base.setup([[.text("Never")]])
        defer { base.finish(setup) }
        #expect(setup.panel.hasConfiguredAgent)
        #expect(await setup.panel.restoreLastUsed())
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.availability == .ready)
    }

    @Test func theLastConversationIsOpenedWithoutSendingAnything() async throws {
        let first = try await base.setup([[.text("First answer.")]])
        defer { base.finish(first) }
        #expect(await base.ask(first, "First question"))
        first.panel.shutdown()

        let second = try await base.setup([[.text("Second answer.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await second.panel.restoreLastUsed())
        #expect(
            second.panel.entries.map(\.kind) == [
                .user(text: "First question", note: nil, selectionCharacters: nil), .assistant(text: "First answer."),
            ])
        #expect(second.provider.requests.isEmpty)
        #expect(!second.panel.isRunning)
        // The conversation goes on in the same file with the first message.
        #expect(await base.ask(second, "Second question"))
        #expect(base.files(second).count == 1)
        let messages = try #require(second.provider.requests.last?.messages)
        #expect(messages.map(\.text).contains { $0.contains("First question") })
    }

    @Test func theLastAgentIsKeptEvenWithoutAConversation() async throws {
        let first = try await base.setup([[.text("x")]])
        defer { base.finish(first) }
        #expect(await first.settings.saveKey("sk-other", for: .openAI))
        first.panel.selectProvider(.openAI)
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await second.settings.saveKey("sk-other", for: .openAI))
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.backend == .api)
        #expect(second.panel.provider == .openAI)
        #expect(second.panel.entries.isEmpty)
    }

    @Test func aConversationUnderExcludedFoldersThatChangedIsNotRestored() async throws {
        let first = try await base.setup([[.text("Answer.")]])
        defer { base.finish(first) }
        #expect(await base.ask(first, "Question"))
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.settings.updateSettings(for: nil) { $0.excludedFolders = ["Private"] }
        #expect(await second.panel.restoreLastUsed())
        // The rules of the history hold: nothing of it is shown as a conversation that goes on, and nothing goes out.
        #expect(second.panel.entries.isEmpty)
        #expect(!second.panel.viewingOnly)
        #expect(second.provider.requests.isEmpty)
    }

    @Test func aConversationThatIsGoneLeavesTheAgentAndAnEmptyPanel() async throws {
        let first = try await base.setup([[.text("Answer.")]])
        defer { base.finish(first) }
        #expect(await base.ask(first, "Question"))
        first.panel.shutdown()
        for name in base.files(first) {
            try FileManager.default.removeItem(at: first.history.appendingPathComponent(name))
        }

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.entries.isEmpty)
        #expect(second.panel.availability == .ready)
    }

    @Test func aConversationThatWasLeftIsNotRestored() async throws {
        let first = try await base.setup([[.text("Answer.")]])
        defer { base.finish(first) }
        #expect(await base.ask(first, "Question"))
        first.panel.newConversation()
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.entries.isEmpty)
        // It is in the history, as before.
        #expect(await base.listed(second).count == 1)
    }

    @Test func aLockedConversationWaitsForTheUnlockAndAgentGetsNothingOfIt() async throws {
        let first = try await base.setup([[.text("It says \(secret).")]], lock: true)
        defer { base.finish(first) }
        #expect(await base.conversation(about: "Secret.md", first))
        try await first.session.lockNote("Secret.md")
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(second.session.locks.state == .locked)
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.entries.isEmpty)
        // Once the notes are unlocked the next start opens it, as the history does, and nothing is sent.
        try await second.session.locks.unlock(password: "pw")
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.entries.last?.kind == .notice(.freshAgentContext))
        #expect(second.provider.requests.isEmpty)
    }

    @Test func aConversationOfAnAgentThatCannotBeUsedAnymoreIsNotRestored() async throws {
        let first = try await base.setup([[.text("Answer.")]])
        defer { base.finish(first) }
        #expect(await base.ask(first, "Question"))
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        // Its provider has no key here, another one is set up.
        await second.settings.removeKey()
        #expect(await second.settings.saveKey("sk-other", for: .openAI))
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.entries.isEmpty)
        #expect(second.panel.provider == .openAI)
        #expect(second.panel.availability == .ready)
    }

    @Test func deletingTheHistoryKeepsTheLastAgent() async throws {
        let first = try await base.setup([[.text("x")]])
        defer { base.finish(first) }
        #expect(await first.settings.saveKey("sk-other", for: .openAI))
        first.panel.selectProvider(.openAI)
        first.panel.deleteAllConversations()
        first.panel.shutdown()

        let second = try await base.setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await second.settings.saveKey("sk-other", for: .openAI))
        #expect(await second.panel.restoreLastUsed())
        #expect(second.panel.provider == .openAI)
    }

    @Test func theNoteOfLastUsedHoldsNoText() async throws {
        let setup = try await base.setup([[.text("Secret answer.")]])
        defer { base.finish(setup) }
        #expect(await base.ask(setup, "Secret question"))
        setup.panel.flushHistory()
        let data = try Data(contentsOf: setup.history.appendingPathComponent(LastUsedState.fileName))
        let text = try #require(String(bytes: data, encoding: .utf8))
        #expect(!text.contains("Secret"))
        #expect(try JSONDecoder().decode(LastUsedState.self, from: data).conversation != nil)
    }
}
