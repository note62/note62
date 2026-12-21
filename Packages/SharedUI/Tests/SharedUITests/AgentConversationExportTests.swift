import AgentKit
import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

/// A fixed moment: 2026-12-13 21:45 in UTC.
private let moment = Date(timeIntervalSince1970: 1_797_198_300)
private let utc = TimeZone(identifier: "UTC") ?? .gmt

private let labels = AgentExportLabels(
    title: "Conversation with Claude Code", agentName: "Claude Code", userHeading: "You",
    agentHeading: "Claude Code")

@Suite struct AgentConversationExportTests {
    @Test func theAgentNameBecomesLowercaseWordsWithHyphens() {
        #expect(AgentConversationExport.slug(ofAgent: "Claude Code") == "claude-code")
        #expect(AgentConversationExport.slug(ofAgent: "  Gemini  CLI! ") == "gemini-cli")
        #expect(AgentConversationExport.slug(ofAgent: "Zvířátko Čeština") == "zviratko-cestina")
        #expect(AgentConversationExport.slug(ofAgent: "GPT-5.1 (mini)") == "gpt-5-1-mini")
        #expect(AgentConversationExport.slug(ofAgent: "///") == "agent")
    }

    @Test func theStampIsSafeForAFileNameAndFollowsTheTimeZone() {
        #expect(AgentConversationExport.stamp(moment, timeZone: utc) == "2026-12-13-2145")
        let prague = TimeZone(identifier: "Europe/Prague") ?? .gmt
        #expect(AgentConversationExport.stamp(moment, timeZone: prague) == "2026-12-13-2245")
        let name = AgentConversationExport.noteName(agent: "Claude Code", date: moment, timeZone: utc)
        #expect(name == "chat-claude-code-2026-12-13-2145")
    }

    @Test func theNoteHasTheFrontmatterTheHeadingAndTheMessagesInCalloutsInOrder() {
        let text = AgentConversationExport.markdown(
            parts: [
                .user("What is due?\nToday."), .step("Read note “Tasks”"), .step("Searched for “due”"),
                .agent("Two tasks.\n\n- a\n- b"), .user("Thanks"),
            ],
            labels: labels, date: moment, timeZone: utc)
        let expected = """
            ---
            type: agent-conversation
            agent: "Claude Code"
            created: 2026-12-13T21:45:00Z
            ---

            # Conversation with Claude Code

            > [!you] You
            >
            > What is due?
            > Today.

            > [!agent] Claude Code
            >
            > Two tasks.
            >
            > - a
            > - b
            >
            > - Read note “Tasks”
            > - Searched for “due”

            > [!you] You
            >
            > Thanks

            """
        #expect(text == expected)
    }

    @Test func stepsWithoutAnAnswerAreACalloutOfTheirOwn() {
        let text = AgentConversationExport.markdown(
            parts: [.user("Q"), .step("Read note “A”"), .user("Q2"), .step("Listed notes")],
            labels: labels, date: moment, timeZone: utc)
        #expect(
            text.contains(
                "> [!you] You\n>\n> Q\n\n> [!agent] Claude Code\n>\n> - Read note “A”\n\n> [!you] You\n>\n> Q2"))
        #expect(text.hasSuffix("> [!agent] Claude Code\n>\n> - Listed notes\n"))
    }

    @Test func theCreatedDateHasTheOffsetOfTheTimeZone() {
        let prague = TimeZone(identifier: "Europe/Prague") ?? .gmt
        #expect(AgentConversationExport.isoDate(moment, timeZone: prague) == "2026-12-13T22:45:00+01:00")
        let newYork = TimeZone(identifier: "America/St_Johns") ?? .gmt
        #expect(AgentConversationExport.isoDate(moment, timeZone: newYork) == "2026-12-13T18:15:00-03:30")
        #expect(AgentConversationExport.isoDate(moment, timeZone: utc) == "2026-12-13T21:45:00Z")
    }

    @Test func theNameOfTheAgentCannotBreakTheFrontmatter() {
        let odd = AgentExportLabels(
            title: "T", agentName: "A\"b\\c: d\n---\nkey: x", userHeading: "You", agentHeading: "A")
        let text = AgentConversationExport.markdown(parts: [.user("Hi")], labels: odd, date: moment, timeZone: utc)
        let document = MarkdownDocument(text)
        let entries = document.frontmatter?.entries.map(\.key)
        #expect(entries == ["type", "agent", "created"])
        #expect(document.frontmatter?.error == nil)
        let agent = document.frontmatter?.entries.first { $0.key == "agent" }?.value.scalarText
        #expect(agent == "A\"b\\c: d --- key: x")
    }

    @Test func aStepThatTouchedSeveralNotesNamesThem() {
        let step = AgentStep(.readNote, [.note("A"), .note("B"), .note("Sub/C"), .protected])
        let item = AgentStepItem(id: 1, step: step, state: .done, input: "cat secret", output: "secret text")
        let text = AgentConversationExport.stepText(item)
        #expect(text.hasPrefix(item.title + ": "))
        #expect(text.contains("A") && text.contains("B") && text.contains("Sub/C"))
        #expect(!text.contains("secret"))
        let one = AgentStep(.readNote, [.note("A")])
        let single = AgentStepItem(id: 2, step: one, state: .done, input: nil, output: nil)
        #expect(AgentConversationExport.stepText(single) == single.title)
    }

    @Test func aStepIsOneLineWhateverItContains() {
        let text = AgentConversationExport.markdown(
            parts: [.step("Ran ls\nsecret output")], labels: labels, date: moment, timeZone: utc)
        #expect(text.contains("- Ran ls secret output\n"))
    }
}

@MainActor @Suite struct AgentSaveConversationTests {
    @Test func theNoteGoesToInboxAgentAndATakenNameGetsANumber() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/old.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let name = AgentConversationExport.noteName(agent: "Claude Code", date: moment, timeZone: utc)
        let first = try await session.saveAgentOutput(name: name, text: "# One\n", folder: nil)
        let second = try await session.saveAgentOutput(name: name, text: "# Two\n", folder: nil)
        #expect(first.path == "Inbox/Agent/chat-claude-code-2026-12-13-2145.md")
        #expect(second.path == "Inbox/Agent/chat-claude-code-2026-12-13-2145 2.md")
        let firstText = try String(contentsOf: folder.url.appendingPathComponent(first.path), encoding: .utf8)
        #expect(withoutNewID(firstText) == "# One\n")
        #expect(session.openNotePath == nil)
    }

    @Test func theNoteGoesToAgentInTheFolderWithTheInboxRole() async throws {
        let folder = try TempFolder()
        try folder.write("Prijate/a.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.inbox, to: "Prijate")
        let note = try await session.saveAgentOutput(name: "chat-x-2026-12-13-2145", text: "text", folder: nil)
        #expect(note.path == "Prijate/Agent/chat-x-2026-12-13-2145.md")
    }

    @Test func emptyTextIsNotSaved() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        var failure: QuickCaptureError?
        do {
            try await session.saveAgentOutput(name: "chat-x", text: " \n", folder: nil)
        } catch {
            failure = error as? QuickCaptureError
        }
        #expect(failure == .empty)
    }
}

@MainActor @Suite struct AgentNewConversationTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    func setup(agents: [String]) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        for id in agents {
            settings.addACPAgent(preset: ACPAgentCommand(id: id, name: "Agent \(id)", executable: "\(id)-acp"))
        }
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func thePlanFollowsHowManyAgentsAreOffered() {
        #expect(NewConversationPlan(choices: []) == .needsSetup)
        #expect(NewConversationPlan(choices: [.acp("a")]) == .startWith(.acp("a")))
        #expect(NewConversationPlan(choices: [.acp("a"), .acp("b")]) == .choose([.acp("a"), .acp("b")]))
    }

    @Test func onlyTheAgentsFoundOnThisMacAreOffered() async throws {
        let setup = try await setup(agents: ["one", "two"])
        defer { finish(setup) }
        let found = setup.panel.startChoices { $0 == "two" }
        #expect(found.contains(.acp("two")))
        #expect(!found.contains(.acp("one")))
        #expect(setup.panel.startChoices { _ in false }.allSatisfy { if case .acp = $0 { false } else { true } })
    }

    @Test func theSoleAgentCanBeStartedWhenTheEmptyPanelUsesAnother() async throws {
        let setup = try await setup(agents: ["one"])
        defer { finish(setup) }
        let panel = setup.panel
        panel.selectBackend(.api)
        #expect(panel.entries.isEmpty)
        #expect(panel.isCurrent(.acp("one")) == false)
        #expect(panel.isCurrent(.provider(panel.provider)))
        panel.startConversation(with: .acp("one"))
        #expect(panel.isCurrent(.acp("one")))
        #expect(!panel.isCurrent(.provider(.anthropic)))
    }

    @Test func aNewConversationDropsTheLimitsOfTheOldAgent() async throws {
        let setup = try await setup(agents: ["one", "two"])
        defer { finish(setup) }
        let panel = setup.panel
        panel.selectBackend(.acp("one"))
        panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        panel.quota = AgentQuota(context: AgentContextUsage(used: 10, size: 100), updatedAt: moment)
        #expect(panel.quota != nil)
        panel.startConversation(with: .acp("two"))
        #expect(panel.quota == nil)
    }

    @Test func theMenuOffersAntigravityAndNoGeminiCLI() async throws {
        let setup = try await setup(agents: [])
        defer { finish(setup) }
        #expect(ACPAgentCommand.presets.contains { $0.id == "antigravity" })
        #expect(!ACPAgentCommand.presets.contains { $0.id == "gemini" })
        let preset = try #require(ACPAgentCommand.presets.first { $0.id == "antigravity" })
        setup.settings.addACPAgent(preset: preset)
        let found = setup.panel.startChoices { _ in true }
        #expect(found.contains(.acp("antigravity")))
        #expect(!found.contains(.acp("gemini")))
    }

    @Test func aNewConversationStartsEmptyWithTheChosenAgent() async throws {
        let setup = try await setup(agents: ["one", "two"])
        defer { finish(setup) }
        let panel = setup.panel
        panel.selectBackend(.acp("one"))
        panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        panel.append(.assistant(text: "Hi"))
        #expect(panel.canSaveConversation)
        panel.startConversation(with: .acp("two"))
        #expect(panel.backend == .acp("two"))
        // The old conversation did not go on with the new agent: nothing is handed over, no divider.
        #expect(panel.entries.isEmpty)
        #expect(panel.handoff.isEmpty)
        #expect(!panel.canSaveConversation)
        #expect(panel.currentAgentName == "Agent two")
    }

    @Test func theExportHoldsTheMessagesAndTheNameOfTheAgent() async throws {
        let setup = try await setup(agents: ["one"])
        defer { finish(setup) }
        let panel = setup.panel
        panel.selectBackend(.acp("one"))
        #expect(panel.conversationExport(at: moment, timeZone: utc) == nil)
        panel.append(.user(text: "Hello", note: "Garden.md", selectionCharacters: nil))
        panel.append(.assistant(text: "Hi there"))
        let export = panel.conversationExport(at: moment, timeZone: utc)
        #expect(export?.name == "chat-agent-one-2026-12-13-2145")
        #expect(export?.text.contains("Hello") == true)
        #expect(export?.text.contains("Hi there") == true)
    }
}
