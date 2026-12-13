import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The agent panel over a scripted provider: nothing here opens a connection or reads a real key.
@MainActor
@Suite struct AgentPanelModelTests {
    static let account = ClaudeConfiguration().apiKeyAccount

    /// A vault with an index, the settings (with a key unless `withKey` is off) and a panel over a script.
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let provider: ScriptedAgentProvider
        let panel: AgentPanelModel
        let models: ModelLog
    }

    /// The model IDs the factory was asked for.
    final class ModelLog: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        var models: [String] { lock.withLock { ids } }
        func record(_ id: String) { lock.withLock { ids.append(id) } }
    }

    private func setup(
        _ answers: [[ScriptedAgentProvider.Step]], withKey: Bool = true,
        files: [String: String] = ["Garden.md": "# Garden\n\n- [ ] Water the plants !!!\n- [ ] Buy seeds\n"]
    ) async throws -> Setup {
        let folder = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        let session = try await makeIndexedSession(folder)
        let secrets = InMemorySecretStore(withKey ? [Self.account: "sk-ant-test-key"] : [:])
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: secrets)
        await settings.refreshKey()
        let provider = ScriptedAgentProvider(answers)
        let models = ModelLog()
        let panel = AgentPanelModel(
            session: session, settings: settings,
            providerFactory: { model, _ in
                models.record(model)
                return provider
            })
        return Setup(
            folder: folder, session: session, settings: settings, provider: provider, panel: panel, models: models)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func ask(_ setup: Setup, _ text: String) async -> Bool {
        setup.panel.draft = text
        setup.panel.send()
        return await eventually { !setup.panel.isRunning }
    }

    private func proposal(in panel: AgentPanelModel) -> (EditProposal, ProposalProblem?)? {
        for entry in panel.entries {
            if case .proposal(let proposal, let problem, _) = entry.kind { return (proposal, problem) }
        }
        return nil
    }

    private func editCall(path: String = "Garden.md") -> ScriptedAgentProvider.Step {
        .tool(
            name: "propose_edit",
            input: .object([
                "path": .string(path),
                "old_text": .string("- [ ] Buy seeds"),
                "new_text": .string("- [ ] Buy seeds @2026-12-14"),
                "summary": .string("Adds a due date."),
            ]))
    }

    // MARK: Conversation

    @Test func streamsTheAnswerIntoTheConversation() async throws {
        let setup = try await setup([[.text("Two "), .text("tasks "), .text("are open.")]])
        defer { finish(setup) }
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })

        #expect(await ask(setup, "  What is open?  "))
        let kinds = setup.panel.entries.map(\.kind)
        #expect(
            kinds == [
                .user(text: "What is open?", note: "Garden.md", selectionCharacters: nil),
                .assistant(text: "Two tasks are open."),
            ])
        #expect(setup.panel.draft.isEmpty)
        #expect(setup.panel.usage.totalTokens > 0)
        // The note of the context went with the message, the key never into the conversation.
        let sent = setup.provider.requests.first?.messages.first?.text ?? ""
        #expect(sent.contains("<note path=\"Garden.md\" role=\"current\">"))
        #expect(sent.contains("Buy seeds"))
        #expect(!sent.contains("sk-ant-test-key"))
    }

    @Test func aSecondMessageContinuesTheConversation() async throws {
        let setup = try await setup([[.text("One.")], [.text("Two.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        #expect(await ask(setup, "Second"))
        #expect(setup.panel.entries.count == 4)
        #expect(setup.provider.requests.last?.messages.count == 3)
    }

    @Test func toolCallsAreShownAndFinish() async throws {
        let setup = try await setup([
            [.tool(name: "read_note", input: .object(["path": .string("Garden.md")]))], [.text("Read it.")],
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Look"))
        let kinds = setup.panel.entries.map(\.kind)
        #expect(kinds.contains(.tool(name: "read_note", isFinished: true, isError: false)))
        #expect(kinds.last == .assistant(text: "Read it."))
    }

    @Test func aToolCallIsDescribedFromItsArguments() async throws {
        let setup = try await setup([
            [
                .tool(name: "read_note", input: .object(["path": .string("Garden.md")])),
                .tool(name: "read_note", input: .object(["path": .string("Missing.md")])),
            ],
            [.text("Read it.")],
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Look"))
        let lines = AgentSteps.lines(setup.panel.entries).compactMap { item -> AgentStepRow? in
            if case .steps(let row) = item { row } else { nil }
        }
        let line = try #require(lines.first)
        #expect(lines.count == 1)
        #expect(
            line.items.map(\.step) == [
                AgentStep(.readNote, [.note("Garden")]), AgentStep(.readNote, [.note("Missing")]),
            ])
        #expect(line.items.first?.input == "read_note\npath: Garden.md")
    }

    @Test func aFailedTurnShowsTheFailure() async throws {
        let setup = try await setup([
            [.text("Half"), .fail(.api(status: 529, type: "overloaded_error", message: "Overloaded", retryAfter: nil))]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Hi"))
        #expect(setup.panel.entries.last?.kind == .failure(.api(status: 529, message: "Overloaded")))
        #expect(!setup.panel.isRunning)
    }

    // MARK: Cancelling and a new conversation

    @Test func cancellingKeepsWhatArrivedAndFreesThePanel() async throws {
        let setup = try await setup([[.text("Part"), .hang], [.text("Again")]])
        defer { finish(setup) }
        setup.panel.draft = "Slow"
        setup.panel.send()
        #expect(setup.panel.isRunning)
        #expect(await eventually { setup.panel.entries.contains { $0.kind == .assistant(text: "Part") } })

        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.panel.entries.last?.kind == .notice(.cancelled))
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Part") })

        // The cancelled turn left no trace in the history: the next request has only the new message.
        #expect(await ask(setup, "Again?"))
        #expect(setup.provider.requests.last?.messages.count == 1)
        #expect(setup.panel.entries.last?.kind == .assistant(text: "Again"))
    }

    @Test func cancellingWithoutARunningTurnDoesNothing() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        setup.panel.cancel()
        #expect(setup.panel.entries.isEmpty)
    }

    @Test func aNewConversationForgetsTheOldOneAndRejectsPendingProposals() async throws {
        let setup = try await setup([[editCall()], [.text("Suggested.")], [.text("Fresh.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        #expect(proposal(in: setup.panel)?.0.status == .pending)

        setup.panel.newConversation()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.usage == TokenUsage())
        #expect(!setup.panel.isRunning)

        #expect(await ask(setup, "Hello"))
        #expect(setup.provider.requests.last?.messages.count == 1)
        // Nothing was written by the abandoned proposal.
        #expect(
            try String(contentsOf: setup.folder.url.appendingPathComponent("Garden.md"), encoding: .utf8).contains(
                "Buy seeds\n"))
    }

    @Test func aNewConversationDuringATurnCancelsItAndIgnoresLateEvents() async throws {
        let setup = try await setup([[.text("Late"), .hang], [.text("Next")]])
        defer { finish(setup) }
        setup.panel.draft = "Slow"
        setup.panel.send()
        #expect(await eventually { setup.panel.entries.count == 2 })
        setup.panel.newConversation()
        #expect(setup.panel.entries.isEmpty)
        try await Task.sleep(for: .milliseconds(150))
        #expect(setup.panel.entries.isEmpty)
        #expect(await ask(setup, "Next?"))
        #expect(setup.panel.entries.last?.kind == .assistant(text: "Next"))
    }

    // MARK: Without a key

    @Test func withoutAKeyNothingIsSent() async throws {
        let setup = try await setup([[.text("Never")]], withKey: false)
        defer { finish(setup) }
        #expect(setup.settings.keyState == .missing)
        #expect(setup.panel.availability == .needsAPIKey)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        setup.panel.send()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.provider.requests.isEmpty)
        #expect(setup.panel.draft == "Hello")

        // Once a key is saved the panel is ready.
        #expect(await setup.settings.saveKey("  sk-ant-new  \n"))
        #expect(setup.panel.availability == .ready)
        #expect(setup.panel.canSend)
    }

    @Test func aProviderThatReportsAMissingKeyShowsIt() async throws {
        let setup = try await setup([[.fail(.missingAPIKey)]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hi"))
        #expect(setup.panel.entries.last?.kind == .failure(.missingAPIKey))
    }

    // MARK: Proposals

    @Test func approvingAProposalWritesTheNote() async throws {
        let setup = try await setup([[editCall()], [.text("I suggest a date.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        #expect(pending.status == .pending)
        #expect(pending.path == "Garden.md")
        #expect(pending.summary == "Adds a due date.")
        #expect(pending.diff.contains { $0.kind == .added && $0.text.contains("@2026-12-14") })
        // Nothing is written before the approval.
        #expect(!(try setup.folder.text("Garden.md")).contains("@2026-12-14"))

        await setup.panel.approve(pending.id)
        let (applied, problem) = try #require(proposal(in: setup.panel))
        #expect(applied.status == .applied)
        #expect(problem == nil)
        #expect(try setup.folder.text("Garden.md").contains("- [ ] Buy seeds @2026-12-14"))
    }

    @Test func rejectingAProposalLeavesTheNoteAlone() async throws {
        let setup = try await setup([[editCall()], [.text("Suggested.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        let before = try setup.folder.text("Garden.md")

        await setup.panel.reject(pending.id)
        #expect(proposal(in: setup.panel)?.0.status == .rejected)
        #expect(try setup.folder.text("Garden.md") == before)

        // A resolved proposal cannot be approved afterwards.
        await setup.panel.approve(pending.id)
        #expect(proposal(in: setup.panel)?.0.status == .rejected)
        #expect(try setup.folder.text("Garden.md") == before)
    }

    @Test func aNoteThatChangedMeanwhileIsAConflict() async throws {
        let setup = try await setup([[editCall()], [.text("Suggested.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        try setup.folder.write("Garden.md", "# Garden\n\n- [ ] Buy seeds and soil\n")

        await setup.panel.approve(pending.id)
        let (conflicted, _) = try #require(proposal(in: setup.panel))
        #expect(conflicted.status == .conflicted)
        #expect(try setup.folder.text("Garden.md") == "# Garden\n\n- [ ] Buy seeds and soil\n")
    }

    @Test func aNewNoteIsCreatedOnApproval() async throws {
        let create = ScriptedAgentProvider.Step.tool(
            name: "create_note",
            input: .object([
                "path": .string("Plans/Spring.md"), "content": .string("# Spring\n"),
                "summary": .string("A note for spring."),
            ]))
        let setup = try await setup([[create], [.text("Here.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Make a note"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        #expect(pending.kind == .create)
        await setup.panel.approve(pending.id)
        #expect(proposal(in: setup.panel)?.0.status == .applied)
        #expect(try setup.folder.text("Plans/Spring.md") == "# Spring\n")
    }

    @Test func aProposalIsNotWrittenIntoAFolderExcludedMeanwhile() async throws {
        let setup = try await setup(
            [[editCall(path: "Personal/Garden.md")], [.text("Done.")]],
            files: ["Personal/Garden.md": "# Garden\n\n- [ ] Buy seeds\n"])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        // The settings change while nothing calls `applySettings()` (the panel is not on screen).
        setup.settings.addExcludedFolder("Personal")
        await setup.panel.approve(pending.id)
        #expect(try setup.folder.text("Personal/Garden.md") == "# Garden\n\n- [ ] Buy seeds\n")
    }

    @Test func streamedTextIsShownInBatches() async throws {
        let pieces = (0..<400).map { ScriptedAgentProvider.Step.text("w\($0) ") }
        let setup = try await setup([pieces])
        defer { finish(setup) }
        #expect(await ask(setup, "Long"))
        let expected = (0..<400).map { "w\($0) " }.joined()
        #expect(setup.panel.entries.last?.kind == .assistant(text: expected))
        #expect(setup.panel.textUpdates < 40)
    }

    // MARK: Context

    @Test func theChipsShowOnlyWhatTheAgentMaySee() async throws {
        let setup = try await setup(
            [], files: ["Garden.md": "# Garden\n", "Personal/Diary.md": "# Diary\n", "Secret.md.n62lock": "x"])
        defer { finish(setup) }
        var source = AgentComposerContext(
            note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Garden"))
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        panel.refreshContext()
        #expect(panel.attachedContext.currentNote == "Garden.md")
        #expect(panel.attachedContext.selection?.text == "Garden")

        // Taking a chip off applies until the note (or the selection) changes.
        panel.dismissNoteChip()
        panel.dismissSelectionChip()
        #expect(panel.attachedContext == AgentContext())
        source.selection = AgentContext.Selection(path: "Garden.md", text: "Garden Beds")
        panel.refreshContext()
        #expect(panel.attachedContext.selection?.text == "Garden Beds")
        source.note = "Personal/Diary.md"
        panel.refreshContext()
        #expect(panel.attachedContext.currentNote == "Personal/Diary.md")

        // Locked and excluded notes get no chip.
        source = AgentComposerContext(note: "Secret.md.n62lock")
        panel.refreshContext()
        #expect(panel.attachedContext == AgentContext())
        setup.settings.addExcludedFolder("Personal")
        source = AgentComposerContext(note: "Personal/Diary.md")
        panel.refreshContext()
        #expect(panel.attachedContext == AgentContext())
    }

    @Test func aDismissedChipComesBackWhenTheContextChangesAndReturns() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\n", "Other.md": "# Other\n"])
        defer { finish(setup) }
        var source = AgentComposerContext(
            note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Garden"))
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        panel.refreshContext()
        panel.dismissNoteChip()
        panel.dismissSelectionChip()
        #expect(panel.attachedContext == AgentContext())

        // Another note, then back to the first one: it is attached again.
        source = AgentComposerContext(note: "Other.md")
        panel.refreshContext()
        #expect(panel.attachedContext.currentNote == "Other.md")
        source = AgentComposerContext(
            note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Garden"))
        panel.refreshContext()
        #expect(panel.attachedContext.currentNote == "Garden.md")
        #expect(panel.attachedContext.selection?.text == "Garden")
    }

    @Test func aNoteOpenedAgainIsAttachedEvenWhenNobodyPolledTheContextInBetween() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\n", "Other.md": "# Other\n"])
        defer { finish(setup) }
        let first = NSObject()
        let second = NSObject()
        let third = NSObject()
        var source = AgentComposerContext(note: "Garden.md", noteToken: ObjectIdentifier(first))
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        panel.refreshContext()
        panel.dismissNoteChip()
        #expect(panel.attachedContext.currentNote == nil)

        // The panel was not on screen (no polling): another note was shown and the first one was opened again.
        source = AgentComposerContext(note: "Other.md", noteToken: ObjectIdentifier(second))
        source = AgentComposerContext(note: "Garden.md", noteToken: ObjectIdentifier(third))
        #expect(panel.attachedContext.currentNote == "Garden.md")
    }

    @Test func aLockedOrExcludedOpenNoteIsReportedAsOffLimits() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\n"])
        defer { finish(setup) }
        var source = AgentComposerContext(note: "Garden.md")
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        #expect(!panel.openNoteIsOffLimits)
        source = AgentComposerContext(note: "Garden.md.n62lock")
        #expect(panel.openNoteIsOffLimits)
        source = AgentComposerContext()
        #expect(!panel.openNoteIsOffLimits)
    }

    @Test func theSelectionIsSentAsAQuote() async throws {
        let setup = try await setup([[.text("Ok.")]])
        defer { finish(setup) }
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: {
                AgentComposerContext(
                    note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Water the plants"))
            },
            providerFactory: { _, _ in setup.provider })
        panel.draft = "Explain"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        #expect(panel.entries.first?.kind == .user(text: "Explain", note: "Garden.md", selectionCharacters: 16))
        let sent = setup.provider.requests.first?.messages.first?.text ?? ""
        #expect(sent.contains("<selection path=\"Garden.md\">\nWater the plants\n</selection>"))
    }

    // MARK: Settings

    @Test func theModelOfTheSettingsAppliesToTheNextRequest() async throws {
        let setup = try await setup([[.text("One.")], [.text("Two.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        setup.settings.setModel("claude-opus-5-5")
        #expect(await ask(setup, "Second"))
        #expect(setup.models.models == [ClaudeConfiguration.defaultModel, "claude-opus-5-5"])
        // The conversation went on.
        #expect(setup.panel.entries.count == 4)
    }

    @Test func changingTheExcludedFoldersStartsANewConversation() async throws {
        let setup = try await setup([[.text("One.")], [.text("Two.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        setup.settings.addExcludedFolder("Personal")
        setup.panel.applySettings()
        #expect(setup.panel.entries.map(\.kind) == [.notice(.foldersChanged)])
        #expect(await ask(setup, "Second"))
        #expect(setup.provider.requests.last?.messages.count == 1)
    }
}

extension TempFolder {
    func text(_ path: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }
}

// MARK: Settings, saving and approval

extension AgentPanelModelTests {
    @Test func aChangeOfTheExcludedFoldersAppliesWithoutAnyViewCallingIt() async throws {
        let setup = try await setup([[.text("One.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        #expect(setup.panel.entries.count == 2)
        // Nothing calls `applySettings()` (the panel is hidden): the model watches the settings itself.
        setup.settings.addExcludedFolder("Personal")
        #expect(await eventually { setup.panel.entries.map(\.kind) == [.notice(.foldersChanged)] })
    }

    @Test func aMessageWaitsForTheOpenNoteToBeWritten() async throws {
        let setup = try await setup([[.text("Ok.")]])
        defer { finish(setup) }
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })
        let note = try #require(setup.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("\n- [ ] Typed just now\n", in: note)
        #expect(note.isDirty)

        #expect(await ask(setup, "What is open?"))
        let sent = setup.provider.requests.first?.messages.first?.text ?? ""
        #expect(sent.contains("Typed just now"))
    }

    @Test func aMessageIsNotSentWhenTheNoteCannotBeWritten() async throws {
        let setup = try await setup([[.text("Never.")]])
        defer { finish(setup) }
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            willSend: { _ in false }, providerFactory: { _, _ in setup.provider })
        panel.draft = "Question"
        panel.send()
        #expect(panel.entries.map(\.kind) == [.notice(.noteNotSaved)])
        #expect(panel.draft == "Question")
        #expect(!panel.isRunning)
        #expect(setup.provider.requests.isEmpty)
    }

    @Test func aProposalIsCheckedAgainstWhatWasTypedInTheNote() async throws {
        let setup = try await setup([[editCall()], [.text("Suggested.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date"))
        let (pending, _) = try #require(proposal(in: setup.panel))
        // The user types into the note and approves before the autosave wrote it.
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })
        let note = try #require(setup.session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("- [ ] Typed meanwhile\n", in: note)

        await setup.panel.approve(pending.id)
        // The typed text reached the file first, so the store saw it: the proposal is a conflict and the file keeps
        // what the user wrote (nothing is overwritten by the proposal or by the pending autosave).
        #expect(proposal(in: setup.panel)?.0.status == .conflicted)
        #expect(try setup.folder.text("Garden.md").contains("Typed meanwhile"))
        #expect(try !setup.folder.text("Garden.md").contains("@2026-12-14"))
    }

    @Test func aProposalIsNotApprovedWhileTheNoteCannotBeWritten() async throws {
        let setup = try await setup([[editCall()], [.text("Suggested.")]])
        defer { finish(setup) }
        let before = try setup.folder.text("Garden.md")
        // The message goes out, but the note of the proposal cannot be written.
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            willSend: { $0 == nil }, providerFactory: { _, _ in setup.provider })
        panel.draft = "Add a date"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        let (pending, _) = try #require(proposal(in: panel))

        await panel.approve(pending.id)
        #expect(proposal(in: panel)?.1 == .noteNotSaved)
        #expect(proposal(in: panel)?.0.status == .pending)
        #expect(try setup.folder.text("Garden.md") == before)
        panel.shutdown()
    }

    @Test func theAgentIsReadyOnlyWhenTheIndexIsComplete() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        #expect(setup.panel.availability == .ready)
        // The index is opened before its first synchronization is done; it is not complete yet.
        setup.session.indexState = .building
        #expect(setup.panel.availability == .needsIndex)
        setup.session.indexState = .failed("disk")
        #expect(setup.panel.availability == .needsIndex)
        setup.session.indexState = .ready
        #expect(setup.panel.availability == .ready)
    }
}
