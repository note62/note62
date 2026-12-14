import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A conversation of the history whose agent or provider is gone is shown for reading and never goes on by itself with
/// whatever the panel has selected: its text is handed over only after the person chooses who gets it (#386).
extension AgentPanelHistoryTests {
    private func record(_ id: UUID, agent: StoredAgent) -> ConversationRecord {
        let date = Date(timeIntervalSince1970: 1_000_000)
        return ConversationRecord(
            id: id, createdAt: date, updatedAt: date, title: "Old chat", agent: agent, excludedFolders: [],
            acpSessionID: "old-session",
            entries: [
                Lossy(.user(text: "Private question", note: nil, selectionCharacters: nil)),
                Lossy(.assistant(text: "Private answer")),
            ])
    }

    private func open(_ record: ConversationRecord, in setup: Setup) throws {
        try setup.panel.historyQueue.sync {
            try store(setup).writePlain(record, evidence: ConversationEvidence(), started: [])
        }
        #expect(setup.panel.openConversation(record.id) == .opened)
    }

    private func recipientNotices(_ setup: Setup) -> [String] {
        setup.panel.entries.compactMap { if case .notice(.recipientGone(let name)) = $0.kind { name } else { nil } }
    }

    /// Everything the earlier text could have gone out with: a request of the provider.
    private func assertNothingWasSent(_ setup: Setup, entriesBefore: Int) {
        #expect(setup.provider.requests.isEmpty)
        #expect(setup.panel.entries.count == entriesBefore)
        #expect(setup.panel.handoff.isEmpty)
    }

    private func earlierTextWentOut(_ setup: Setup) -> Bool {
        let texts = setup.provider.requests.flatMap { $0.messages.map(\.text) }
        return texts.contains { $0.contains("Private question") } && texts.contains { $0.contains("Private answer") }
    }

    @Test func aConversationWithADeletedACPAgentIsReadOnlyUntilTheFirstChoice() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent")
        try open(record(UUID(), agent: agent), in: setup)

        // It is not moved to the provider the panel has selected, and it says who it was held with.
        #expect(setup.panel.backend == .acp("deleted-agent"))
        #expect(setup.panel.recipientGone)
        #expect(setup.panel.availability == .acpAgentMissing)
        #expect(recipientNotices(setup) == ["Deleted Agent"])
        #expect(setup.panel.conversation?.acpResume == nil)
        let shown = setup.panel.entries.count

        setup.panel.draft = "Next question"
        setup.panel.send()
        assertNothingWasSent(setup, entriesBefore: shown)
        // A change of the settings does not close it either.
        setup.panel.applySettings()
        #expect(setup.panel.entries.count == shown)
        #expect(setup.panel.backend == .acp("deleted-agent"))

        // The choice of the provider is what hands the text over.
        setup.panel.selectBackend(.api)
        #expect(!setup.panel.recipientGone)
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func aQuickActionDoesNotCarryTheTextOfAConversationWithoutARecipient() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent")
        try open(record(UUID(), agent: agent), in: setup)
        setup.panel.leaveConversationThatCannotGoOn()
        // The conversation is left, not continued: the panel starts again with nothing of it.
        #expect(!setup.panel.recipientGone)
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.handoff.isEmpty)
        #expect(setup.provider.requests.isEmpty)
    }

    @Test func aConversationWithADeletedRemoteAgentIsReadOnlyUntilTheFirstChoice() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "remote", provider: nil, acpID: "deleted-remote", name: "Server Agent")
        try open(record(UUID(), agent: agent), in: setup)

        #expect(setup.panel.backend == .remote("deleted-remote"))
        #expect(setup.panel.recipientGone)
        #expect(setup.panel.availability == .acpAgentMissing)
        #expect(recipientNotices(setup) == ["Server Agent"])
        let shown = setup.panel.entries.count

        setup.panel.draft = "Next question"
        setup.panel.send()
        assertNothingWasSent(setup, entriesBefore: shown)

        setup.panel.selectProvider(.anthropic)
        #expect(!setup.panel.recipientGone)
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func aProviderThatIsNotKnownIsNotReplacedByTheOneOfThePanel() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "api", provider: "removed-provider", acpID: nil, name: "Removed")
        try open(record(UUID(), agent: agent), in: setup)

        #expect(setup.panel.recipientGone)
        #expect(recipientNotices(setup) == ["Removed"])
        let shown = setup.panel.entries.count
        setup.panel.draft = "Next question"
        setup.panel.send()
        assertNothingWasSent(setup, entriesBefore: shown)

        // Choosing the very provider the panel shows is an explicit choice too.
        setup.panel.selectProvider(setup.panel.provider)
        #expect(!setup.panel.recipientGone)
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func aProviderWithoutAKeyKeepsTheConversationAndSendsNothingToAnotherOne() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        await setup.settings.refreshKey(for: .openAI)
        let agent = StoredAgent(backend: "api", provider: "openai", acpID: nil, name: "OpenAI")
        try open(record(UUID(), agent: agent), in: setup)

        // The provider is the one of the conversation, not the one of the panel, and without its key nothing goes out.
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .openAI)
        #expect(setup.panel.availability == .needsAPIKey)
        let shown = setup.panel.entries.count
        setup.panel.draft = "Next question"
        setup.panel.send()
        #expect(setup.provider.requests.isEmpty)
        #expect(setup.panel.entries.count == shown)

        setup.panel.selectProvider(.anthropic)
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func anExistingAgentStillContinuesWithoutAChoice() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude")
        try open(record(UUID(), agent: agent), in: setup)
        #expect(!setup.panel.recipientGone)
        #expect(recipientNotices(setup).isEmpty)
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func continuingWithAnAgentKeepsTheConversationAndHandsItOver() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent")
        try open(record(UUID(), agent: agent), in: setup)
        #expect(setup.panel.awaitsRecipient)
        let shown = setup.panel.entries.count

        // Unlike a new conversation, the choice keeps the messages and the earlier text goes to the chosen agent.
        setup.panel.continueConversation(with: .provider(.anthropic))
        #expect(!setup.panel.awaitsRecipient)
        #expect(setup.panel.entries.count >= shown)
        #expect(setup.panel.entries.contains { if case .user = $0.kind { true } else { false } })
        #expect(await ask(setup, "Next question"))
        #expect(earlierTextWentOut(setup))
    }

    @Test func startingANewConversationDropsTheConversationWithoutARecipient() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent")
        try open(record(UUID(), agent: agent), in: setup)

        setup.panel.startConversation(with: .provider(.anthropic))
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.handoff.isEmpty)
        #expect(!setup.panel.awaitsRecipient)
    }

    @Test func continueWithoutAMissingRecipientStartsANewConversation() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude")
        try open(record(UUID(), agent: agent), in: setup)
        #expect(!setup.panel.awaitsRecipient)

        setup.panel.continueConversation(with: .provider(.anthropic))
        #expect(setup.panel.entries.isEmpty)
    }

    @Test func theOnlyConfiguredProviderIsOfferedAsTheRecipientOfAConversationWithoutOne() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let agent = StoredAgent(backend: "api", provider: "removed-provider", acpID: nil, name: "Removed")
        try open(record(UUID(), agent: agent), in: setup)
        #expect(setup.panel.recipientGone)

        // The provider the panel shows is the only one set up: it is a choice here, not "already selected".
        let offered = setup.panel.providerMenuChoices(.iOS)
        #expect(!offered.isEmpty)
        #expect(offered.contains(setup.panel.provider))
        #expect(!setup.panel.isSelected(setup.panel.provider))
        // The same list feeds the continue bar of the Mac.
        #expect(setup.panel.startChoices { _ in false }.contains(.provider(setup.panel.provider)))
        setup.panel.continueConversation(with: .provider(setup.panel.provider))
        #expect(setup.panel.isSelected(setup.panel.provider))
        // Once the person has chosen, a single provider has nothing left to choose.
        #expect(setup.panel.providerMenuChoices(.iOS).isEmpty || offered.count > 1)
    }

    /// A save of the open conversation that nobody asked for (a renamed note makes it dirty).
    private func saveAfterARename(_ setup: Setup, id: UUID) throws -> StoredAgent {
        setup.panel.followMoves([(from: "a.md", to: "b.md")])
        setup.panel.saveHistoryNow()
        return try store(setup).readPlain(id).agent
    }

    @Test(arguments: [
        StoredAgent(backend: "api", provider: "removed-provider", acpID: nil, name: "Removed"),
        StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent"),
        StoredAgent(backend: "remote", provider: nil, acpID: "deleted-remote", name: "Server Agent"),
    ])
    func aSaveWithoutAChoiceKeepsTheStoredRecipient(agent: StoredAgent) async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let id = UUID()
        try open(record(id, agent: agent), in: setup)
        #expect(setup.panel.recipientGone)
        #expect(setup.panel.currentAgentName == agent.name)

        #expect(try saveAfterARename(setup, id: id) == agent)
        // Opened again, it still has no recipient.
        setup.panel.newConversation()
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(setup.panel.recipientGone)
        // The exported text names the agent it was held with.
        #expect(setup.panel.conversationExport(at: Date(timeIntervalSince1970: 0))?.text.contains(agent.name) == true)
    }

    @Test func theChoiceOfAnAgentChangesWhatIsSaved() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        let id = UUID()
        let agent = StoredAgent(backend: "acp", provider: nil, acpID: "deleted-agent", name: "Deleted Agent")
        try open(record(id, agent: agent), in: setup)
        setup.panel.continueConversation(with: .provider(.anthropic))
        let saved = try saveAfterARename(setup, id: id)
        #expect(saved.backend == "api")
        #expect(saved.provider == "anthropic")
    }
}
