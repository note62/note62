import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The panel over an ACP agent played by a script (`ScriptedACPAgent`): no process is started, no real agent runs.
private let gardenFile: JSONValue = ["file_path": "Garden.md"]

@MainActor
@Suite struct AgentPanelACPTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let agent: ScriptedACPAgent
        let panel: AgentPanelModel
        let launches: Launches
    }

    func setup(
        _ prompts: [[ScriptedACPAgent.Step]], sandboxed: Bool = false, mcp: [ACPMCPServer] = [],
        launchError: ACPError? = nil, secrets: [String: String] = [:], permission: AgentAccess = .ask,
        modes: JSONValue? = nil, store: MemoryAgentSettingsStore = MemoryAgentSettingsStore(), notes: [JSONValue] = []
    ) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: store, secrets: InMemorySecretStore(secrets))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        settings.setAccess(permission)
        let agent = ScriptedACPAgent(prompts, modes: modes, notesBeforeSession: notes)
        let launches = Launches()
        let launcher: ACPAgentLauncher = { command, directory in
            launches.record(command)
            if let launchError { throw launchError }
            return try await agent.launcher(command, directory)
        }
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: launcher, isSandboxed: sandboxed,
            mcpServers: { _ in mcp })
        return Setup(
            folder: folder, session: session, settings: settings, agent: agent, panel: panel, launches: launches)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    func ask(_ setup: Setup, _ text: String, wait: Bool = true) async -> Bool {
        setup.panel.draft = text
        setup.panel.send()
        return wait ? await eventually { !setup.panel.isRunning } : true
    }

    private func toolCards(_ panel: AgentPanelModel) -> [AgentToolCard] {
        panel.entries.compactMap { if case .toolCall(let card) = $0.kind { card } else { nil } }
    }

    private func permissionCards(_ panel: AgentPanelModel) -> [AgentPermissionCard] {
        panel.entries.compactMap { if case .permission(let card) = $0.kind { card } else { nil } }
    }

    private func proposal(_ panel: AgentPanelModel) -> EditProposal? {
        for entry in panel.entries { if case .proposal(let proposal, _, _) = entry.kind { return proposal } }
        return nil
    }

    private func failure(_ panel: AgentPanelModel) -> AgentFailure? {
        for entry in panel.entries { if case .failure(let failure) = entry.kind { return failure } }
        return nil
    }

    private func notices(_ panel: AgentPanelModel) -> [AgentNotice] {
        panel.entries.compactMap { if case .notice(let notice) = $0.kind { notice } else { nil } }
    }

    private func waitForPrompt(_ setup: Setup) async -> Bool {
        await eventually { setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" } }
    }

    // MARK: Conversation

    @Test func theDefaultAgentOfTheSettingsIsChosen() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        #expect(setup.panel.backend == .acp("fake"))
        #expect(setup.panel.choices == [.api, .onDevice, .acp("fake")])
        #expect(setup.panel.acpAgentName == "Fake Agent")
        #expect(setup.panel.availability == .ready)
    }

    @Test func streamsTextPlanAndToolCards() async throws {
        let setup = try await setup([
            [
                .plan([.init("Read the note", "in_progress"), .init("Answer", "pending")]),
                .toolCall(id: "t1", title: "Read Garden.md", kind: "read", status: "in_progress"),
                .toolUpdate(id: "t1", status: "completed", text: "2 tasks"),
                .plan([.init("Read the note", "completed"), .init("Answer", "in_progress")]),
                .text("Two "), .text("tasks "), .text("are open."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "What is open?"))

        let kinds = setup.panel.entries.map(\.kind)
        // Not `#expect`: a failed expectation goes on, and the indices below would crash instead of reporting it.
        try #require(kinds.count == 4, "\(kinds)")
        #expect(kinds[0] == .user(text: "What is open?", note: nil, selectionCharacters: nil))
        // The plan came twice and is one entry, with the last state.
        #expect(
            kinds[1]
                == .plan([
                    AgentPlanItem(content: "Read the note", status: .completed),
                    AgentPlanItem(content: "Answer", status: .inProgress),
                ]))
        let card = try #require(toolCards(setup.panel).first)
        #expect(toolCards(setup.panel).count == 1)
        #expect(card.title == "Read Garden.md")
        #expect(card.kind == .read)
        #expect(card.status == .completed)
        // The call names no file, so its result is not kept.
        #expect(card.detail == nil)
        #expect(kinds[3] == .assistant(text: "Two tasks are open."))
    }

    @Test func theSessionStartsInTheVaultWithTheMCPServerOfNote62() async throws {
        let server = ACPMCPServer.http(
            name: "note62", url: "http://127.0.0.1:1/mcp", headers: ["Authorization": "Bearer placeholder"])
        let setup = try await setup([[.text("Hi.")]], mcp: [server])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        #expect(setup.agent.workingDirectory == setup.session.vault.rootURL.standardizedFileURL.path)
        #expect(setup.agent.mcpServers.count == 1)
        #expect(setup.agent.mcpServers.first?["name"]?.stringValue == "note62")
        // The agent was started once, with the command of the settings.
        #expect(setup.launches.commands.map(\.executable) == ["fake-acp"])
    }

    @Test func aSecondMessageUsesTheSameAgent() async throws {
        let setup = try await setup([[.text("One.")], [.text("Two.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First"))
        #expect(await ask(setup, "Second"))
        #expect(setup.launches.commands.count == 1)
        let assistant = setup.panel.entries.compactMap { entry -> String? in
            if case .assistant(let text) = entry.kind { text } else { nil }
        }
        #expect(assistant == ["One.", "Two."])
    }

    @Test func theSecretVariablesOfTheAgentGoToItsEnvironment() async throws {
        let setup = try await setup([[.text("Hi.")]])
        defer { finish(setup) }
        #expect(await setup.settings.saveACPSecret(agent: "fake", variable: "FAKE_API_KEY", value: "secret-value"))
        #expect(await ask(setup, "Hello"))
        #expect(setup.launches.commands.first?.environment["FAKE_API_KEY"] == "secret-value")
    }

    @Test func theContextGoesToTheAgentAsLinks() async throws {
        let setup = try await setup([[.text("Hi.")]])
        defer { finish(setup) }
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })
        #expect(await ask(setup, "Hello"))
        let prompt = setup.agent.messages.first { $0["method"]?.stringValue == "session/prompt" }
        let blocks = prompt?["params"]?["prompt"]?.arrayValue ?? []
        #expect(blocks.contains { $0["type"]?.stringValue == "resource_link" })
        #expect(blocks.first?["text"]?.stringValue == "Hello")
    }

    // MARK: Permissions

    @Test func aPermissionRequestIsACardAndTheChoiceGoesToTheAgent() async throws {
        let setup = try await setup([
            [
                .permission(
                    title: "Edit Garden.md",
                    options: [
                        .init("allow", "Allow once", "allow_once"),
                        .init("deny", "Reject", "reject_once"),
                    ], rawInput: gardenFile),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Edit it", wait: false))
        #expect(await eventually { !permissionCards(setup.panel).isEmpty })
        let card = try #require(permissionCards(setup.panel).first)
        #expect(card.title == "Edit Garden.md")
        #expect(card.state == .pending)
        #expect(card.options.map(\.name) == ["Allow once", "Reject"])
        #expect(card.options.map(\.allows) == [true, false])
        #expect(setup.panel.isRunning)

        // An option the agent did not offer is ignored.
        setup.panel.answerPermission(card.id, option: "forever")
        #expect(permissionCards(setup.panel).first?.state == .pending)

        setup.panel.answerPermission(card.id, option: "allow")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(permissionCards(setup.panel).first?.state == .chosen(optionID: "allow"))
        #expect(setup.agent.outcomes == ["permission:allow"])
    }

    @Test func aRejectingChoiceIsPassedOnToo() async throws {
        let setup = try await setup([
            [
                .permission(title: "Delete", options: [.init("no", "Reject", "reject_once")], rawInput: gardenFile)
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Delete it", wait: false))
        #expect(await eventually { !permissionCards(setup.panel).isEmpty })
        setup.panel.answerPermission(try #require(permissionCards(setup.panel).first).id, option: "no")
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.agent.outcomes == ["permission:no"])
    }

    @Test func cancellingAnswersAWaitingPermissionAsCancelled() async throws {
        let setup = try await setup([
            [
                .permission(title: "Edit", options: [.init("yes", "Allow", "allow_once")], rawInput: gardenFile)
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Edit it", wait: false))
        #expect(await eventually { !permissionCards(setup.panel).isEmpty })

        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(permissionCards(setup.panel).first?.state == .cancelled)
        #expect(setup.agent.outcomes == ["permission:cancelled"])
        #expect(notices(setup.panel) == [.cancelled])
    }

    // MARK: Writes

    @Test func aWriteIsAProposalThatIsAppliedOnApproval() async throws {
        let setup = try await setup([
            [
                .write(path: "Garden.md", content: "# Garden\n\n- [ ] Water the plants\n- [ ] Buy seeds @2026-12-14\n"),
                .text("Written."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Add a date", wait: false))
        #expect(await eventually { proposal(setup.panel) != nil })
        let pending = try #require(proposal(setup.panel))
        #expect(pending.status == .pending)
        #expect(pending.diff.contains { $0.kind == .added && $0.text.contains("@2026-12-14") })
        #expect(setup.panel.isAgentWrite(pending.id))
        // Nothing on the disk, and the agent still waits.
        #expect(!(try setup.folder.text("Garden.md")).contains("@2026-12-14"))
        #expect(setup.agent.outcomes.isEmpty)

        await setup.panel.approve(pending.id)
        #expect(await eventually { !setup.panel.isRunning })
        #expect(proposal(setup.panel)?.status == .applied)
        #expect(try setup.folder.text("Garden.md").contains("- [ ] Buy seeds @2026-12-14"))
        #expect(setup.agent.outcomes == ["write:ok"])
    }

    @Test func aRejectedWriteGivesTheAgentAnErrorAndLeavesTheNote() async throws {
        let setup = try await setup([[.write(path: "Garden.md", content: "Replaced\n")]])
        defer { finish(setup) }
        let before = try setup.folder.text("Garden.md")
        #expect(await ask(setup, "Replace it", wait: false))
        #expect(await eventually { proposal(setup.panel) != nil })
        await setup.panel.reject(try #require(proposal(setup.panel)).id)
        #expect(await eventually { !setup.panel.isRunning })
        #expect(proposal(setup.panel)?.status == .rejected)
        #expect(try setup.folder.text("Garden.md") == before)
        #expect(setup.agent.outcomes.count == 1)
        #expect(setup.agent.outcomes.first?.hasPrefix("write:error:") == true)
    }

    @Test func aWriteOfANewNoteIsAProposalToCreateIt() async throws {
        let setup = try await setup([[.write(path: "Ideas.md", content: "# Ideas\n")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Make a note", wait: false))
        #expect(await eventually { proposal(setup.panel) != nil })
        let pending = try #require(proposal(setup.panel))
        #expect(pending.kind == .create)
        await setup.panel.approve(pending.id)
        #expect(await eventually { !setup.panel.isRunning })
        #expect(try setup.folder.text("Ideas.md") == "# Ideas\n")
    }

    @Test func aWriteIntoAnExcludedFolderIsRefusedWithoutAProposal() async throws {
        let setup = try await setup([[.write(path: "Personal/Diary.md", content: "x\n")]])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Write it"))
        #expect(proposal(setup.panel) == nil)
        #expect(setup.agent.outcomes.first?.hasPrefix("write:error:") == true)
    }

    @Test func cancellingRejectsAWaitingWrite() async throws {
        let setup = try await setup([[.write(path: "Garden.md", content: "Replaced\n")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Replace it", wait: false))
        #expect(await eventually { proposal(setup.panel) != nil })
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(proposal(setup.panel)?.status == .rejected)
        #expect(try setup.folder.text("Garden.md").contains("Water the plants"))
        #expect(setup.agent.outcomes.first?.hasPrefix("write:error:") == true)
    }

    // MARK: Cancelling, crashes, failures

    @Test func cancellingEndsATurnTheAgentDoesNotFinish() async throws {
        let setup = try await setup([[.text("Thinking"), .hang], [.text("Second.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Think", wait: false))
        #expect(await waitForPrompt(setup))
        #expect(await eventually { setup.panel.entries.contains { $0.kind == .assistant(text: "Thinking") } })

        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        // What had arrived stays, and the panel is free for another message.
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Thinking") })
        #expect(notices(setup.panel) == [.cancelled])
        #expect(await ask(setup, "Again"))
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Second.") })
    }

    @Test func aCrashedAgentShowsAFailureAndFreesThePanel() async throws {
        let setup = try await setup([[.text("Starting"), .crash]])
        defer { finish(setup) }
        #expect(await ask(setup, "Go"))
        guard case .acpDisconnected(let detail)? = failure(setup.panel) else {
            Issue.record("Expected a disconnection, got \(String(describing: failure(setup.panel)))")
            return
        }
        #expect(!detail.isEmpty)
        // Shown once, though both the turn and the connection report it.
        let failures = setup.panel.entries.filter { if case .failure = $0.kind { true } else { false } }
        #expect(failures.count == 1)
        #expect(!setup.panel.isRunning)
    }

    @Test func aCrashRejectsWhatWaitedForApproval() async throws {
        let setup = try await setup([[.write(path: "Garden.md", content: "Replaced\n"), .text("never")]])
        defer { finish(setup) }
        let panel = setup.panel
        #expect(await ask(setup, "Replace it", wait: false))
        #expect(await waitUntil(watching: { _ = panel.entries }, until: { proposal(panel) != nil }))
        await setup.agent.crash()
        let watch: @MainActor () -> Void = { _ = (panel.isRunning, panel.entries) }  // the turn can end first
        #expect(await waitUntil(watching: watch, until: { !panel.isRunning && proposal(panel)?.status == .rejected }))
        #expect(try setup.folder.text("Garden.md").contains("Water the plants"))
    }

    @Test func anAgentThatCannotBeStartedShowsWhy() async throws {
        let setup = try await setup([], launchError: .launchFailed("The command 'fake-acp' was not found."))
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        #expect(failure(setup.panel) == .acpLaunch("The command 'fake-acp' was not found."))
        #expect(!setup.panel.isRunning)
    }

    @Test func anErrorOfTheAgentIsShown() async throws {
        let setup = try await setup([[.fail(code: -32000, message: "Authentication required")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        guard case .other(let detail)? = failure(setup.panel) else {
            Issue.record("Expected an error of the agent")
            return
        }
        #expect(detail.contains("Authentication required"))
    }

    // MARK: Sandbox

    @Test func aSandboxedBuildDoesNotStartAnAgent() async throws {
        let setup = try await setup([[.text("Hi.")]], sandboxed: true)
        defer { finish(setup) }
        #expect(setup.panel.backend == .acp("fake"))
        #expect(setup.panel.availability == .acpSandboxed)
        setup.panel.draft = "Hello"
        #expect(!setup.panel.canSend)
        setup.panel.send()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.launches.commands.isEmpty)
        #expect(setup.panel.draft == "Hello")
    }

    @Test func theDirectBuildIsNeverSandboxedAndRunsTheAgent() async throws {
        let sandboxEnvironment = ["APP_SANDBOX_CONTAINER_ID": "com.note62.app"]
        #expect(ACPSupport.isSandboxed(isDirectBuild: false, environment: sandboxEnvironment))
        #expect(!ACPSupport.isSandboxed(isDirectBuild: false, environment: [:]))
        // NOTE62_DIRECT: not sandboxed, whatever the environment says.
        let direct = ACPSupport.isSandboxed(isDirectBuild: true, environment: sandboxEnvironment)
        #expect(!direct)

        let setup = try await setup([[.text("Hello from the agent.")]], sandboxed: direct)
        defer { finish(setup) }
        #expect(setup.panel.availability == .ready)
        #expect(await ask(setup, "Hello"))
        #expect(setup.launches.commands.count == 1)
        #expect(setup.panel.entries.contains { $0.kind == .assistant(text: "Hello from the agent.") })
    }

    @Test func aLauncherThatFailsInTheSandboxIsExplainedAsSuch() async throws {
        // The panel believed it could launch, but the launcher says no (the sandbox variable can appear late).
        let setup = try await setup([], launchError: .launchFailed("Local agents cannot be started."))
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        #expect(failure(setup.panel) == .acpLaunch("Local agents cannot be started."))
    }

    // MARK: Choosing the agent

    @Test func switchingTheAgentKeepsTheConversationWithADivider() async throws {
        let setup = try await setup([[.text("From the agent.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        let before = setup.panel.entries.count
        #expect(before > 0)

        setup.panel.selectBackend(.api)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.entries.count == before + 1)
        if case .notice(.switchedTo)? = setup.panel.entries.last?.kind {} else { Issue.record("no divider") }

        setup.panel.selectBackend(.acp("unknown"))
        #expect(setup.panel.backend == .api)
    }

    @Test func removingTheChosenAgentFallsBackToTheAPI() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        await setup.settings.removeACPAgent("fake")
        setup.panel.applySettings()
        #expect(setup.panel.backend == .api)
        #expect(setup.settings.settings.defaultAgentID == nil)
    }

    @Test func changingTheExcludedFoldersStartsANewConversationWithTheAgent() async throws {
        let setup = try await setup([[.text("One.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        // The agent announced its options, which gave the vault settings of its own: the folder goes there.
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.excludedFolders.append("Personal") }
        setup.panel.applySettings()
        #expect(setup.panel.entries.map(\.kind) == [.notice(.foldersChanged)])
    }

    // MARK: Changes outside ACP

    @Test func filesTheAgentChangedWithItsOwnToolsAreListed() async throws {
        let setup = try await setup([[.text("Working"), .hang]])
        defer { finish(setup) }
        #expect(await ask(setup, "Work", wait: false))
        #expect(await waitForPrompt(setup))
        try setup.folder.write("Agent.md", "# Written by the agent\n")

        #expect(
            await eventually {
                setup.panel.entries.contains { if case .externalChanges = $0.kind { true } else { false } }
            })
        let paths = setup.panel.entries.compactMap { entry -> [String]? in
            if case .externalChanges(let paths, _) = entry.kind { paths } else { nil }
        }.flatMap { $0 }
        #expect(paths.contains("Agent.md"))
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
    }

    @Test func changesBetweenTurnsAreNotTheAgents() async throws {
        let setup = try await setup([[.text("Done.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        try setup.folder.write("Mine.md", "# Mine\n")
        try await Task.sleep(for: .milliseconds(600))
        #expect(!setup.panel.entries.contains { if case .externalChanges = $0.kind { true } else { false } })
    }
}

extension AgentPanelACPTests {
    @Test func foldersExcludedWhileTheAgentStartsAreAppliedToTheRunThatIsPublished() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agents = [ScriptedACPAgent([]), ScriptedACPAgent([[.text("Done.")]])]
        let launches = Launches()
        let launcher: ACPAgentLauncher = { command, directory in
            launches.record(command)
            return try await agents[launches.commands.count - 1].launcher(command, directory)
        }
        var excluded = false
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: launcher, isSandboxed: false,
            mcpServers: { _ in
                // Runs while the first agent is starting (after `initialize`, before `session/new` is answered).
                if !excluded {
                    excluded = true
                    settings.addExcludedFolder("Personal")
                }
                return []
            })
        defer {
            panel.shutdown()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        panel.draft = "Hello"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        // The first agent started with the old restrictions: it is dropped, the second one runs the turn.
        #expect(launches.commands.count == 2)
        #expect(panel.acp.run?.excludedFolders == ["Personal"])
        let prompted = { (agent: ScriptedACPAgent) in
            agent.messages.contains { $0["method"]?.stringValue == "session/prompt" }
        }
        #expect(!prompted(agents[0]))
        #expect(prompted(agents[1]))
    }
}

// MARK: Order of the events

extension AgentPanelACPTests {
    /// #126: the turn ends only after the stream has delivered its last update, however late that is. The panel used
    /// to give up after two seconds, so on a slow machine the turn ended with half of the answer in the transcript.
    @Test func theTurnWaitsForTheUpdatesStillOnTheirWayThroughTheStream() async throws {
        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var isOpen = false
            var open: Bool { lock.withLock { isOpen } }
            func release() { lock.withLock { isOpen = true } }
        }
        let setup = try await setup([
            [.toolCall(id: "t1", title: "Read Garden.md", kind: "read", status: "in_progress"), .text("Done.")]
        ])
        defer { finish(setup) }
        let gate = Gate()
        // The stream is held back at the text, as if the main actor were busy: `prompt` has returned by then.
        setup.panel.acpEventGate = { event in
            guard case .update(_, .agentMessageChunk) = event else { return }
            while !gate.open { try? await Task.sleep(for: .milliseconds(5)) }
        }
        _ = await ask(setup, "Go", wait: false)
        #expect(await eventually { !self.toolCards(setup.panel).isEmpty })
        // Longer than the two seconds the panel used to wait for the end of the turn at most.
        try await Task.sleep(for: .milliseconds(2300))
        #expect(setup.panel.isRunning)
        #expect(setup.panel.entries.count == 2)
        gate.release()
        #expect(await eventually { !setup.panel.isRunning })
        let kinds = setup.panel.entries.map(\.kind)
        try #require(kinds.count == 3, "\(kinds)")
        #expect(kinds[2] == .assistant(text: "Done."))
    }
}

extension AgentPanelACPTests {
    @Test func removingTheChosenAgentKeepsTheModelOfTheDevice() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        setup.settings.setProvider(.appleOnDevice)
        let panel = AgentPanelModel(
            session: setup.session, settings: setup.settings, acpLauncher: setup.agent.launcher, isSandboxed: false,
            mcpServers: { _ in [] })
        defer { panel.shutdown() }
        #expect(panel.backend == .acp("fake"))
        #expect(panel.provider == .appleOnDevice)
        await setup.settings.removeACPAgent("fake")
        panel.applySettings()
        #expect(panel.backend == .onDevice)
        #expect(panel.provider == .appleOnDevice)
    }

    @Test func theAPIChosenInsteadOfTheDeviceModelSurvivesTheNextSettingsCheck() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        setup.settings.setProvider(.appleOnDevice)
        let panel = AgentPanelModel(
            session: setup.session, settings: setup.settings, acpLauncher: setup.agent.launcher, isSandboxed: false,
            mcpServers: { _ in [] })
        defer { panel.shutdown() }
        panel.selectBackend(.api)
        #expect(panel.backend == .api)
        let chosen = panel.provider
        #expect(chosen != .appleOnDevice)
        // The settings are checked again when a message is sent.
        panel.applySettings()
        #expect(panel.backend == .api)
        #expect(panel.provider == chosen)
    }
}
