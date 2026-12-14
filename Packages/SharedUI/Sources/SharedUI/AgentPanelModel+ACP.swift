import AgentKit
import Foundation
import VaultKit

// The conversation of the panel with an ACP agent (docs/08, "ACP klient"). `ACPClient` of AgentKit does the
// protocol; this file turns its events into the entries of the panel, answers permission requests through a card and
// starts and ends the agent. Nothing here speaks JSON-RPC.

extension AgentPanelModel {
    // MARK: Choosing the agent

    /// The agents the header offers: the API and the ACP agents of the settings.
    public var choices: [AgentBackend] {
        let enabled = effective
        var result: [AgentBackend] = []
        if ProviderChoice.allCases.contains(where: {
            $0 != .appleOnDevice && enabled.isAgentEnabled(AgentChoiceKey.api($0))
        }) {
            result.append(.api)
        }
        if enabled.isAgentEnabled(AgentChoiceKey.device) { result.append(.onDevice) }
        return result + acpChoices + remoteChoices
    }

    /// The providers of the direct API the header offers: the ones that are on in the settings and set up.
    public var providerChoices: [ProviderChoice] {
        let enabled = effective
        return ProviderChoice.allCases.filter { choice in
            enabled.isAgentEnabled(choice == .appleOnDevice ? AgentChoiceKey.device : AgentChoiceKey.api(choice))
                && isConfigured(choice)
        }
    }

    /// Whether the conversation talks to this provider (not to an ACP agent).
    public func isSelected(_ choice: ProviderChoice) -> Bool {
        if backend.usesACP { return false }
        return provider == choice
    }

    /// The ACP agents of the settings the header offers.
    /// The ones the person switched off in the settings are left out, and all of them in a sandboxed build, which
    /// cannot start them.
    public var acpChoices: [AgentBackend] {
        guard !isSandboxed else { return [] }
        let enabled = effective
        return enabled.acpAgents.filter { enabled.isAgentEnabled(AgentChoiceKey.acp($0.id)) }.map {
            .acp($0.id)
        }
    }

    /// Chooses the provider of the direct API and switches to it. The conversation ends (the providers do not
    /// share it) and the next message starts a new one.
    public func selectProvider(_ choice: ProviderChoice) {
        providerChosenHere = true
        let target: AgentBackend = choice == .appleOnDevice ? .onDevice : .api
        guard choice != provider || backend != target else { return }
        backend = target
        provider = choice
        handOver()
        selectionBox.value = settings.selection(for: choice, vault: vault.id)
        if let kind = choice.kind { Task { await settings.refreshKey(for: kind) } }
    }

    /// Switches to another agent. The conversation ends (the agents do not share it) and the next message starts a
    /// new one with the chosen agent.
    public func selectBackend(_ new: AgentBackend) {
        guard new != backend else { return }
        if isMissingAgent(new) { return }
        backend = new
        // The provider of the panel follows the backend: the device model is its own backend.
        if new == .onDevice {
            provider = .appleOnDevice
        } else if new == .api, provider == .appleOnDevice {
            // An explicit choice (the "Use the API" button): the default of the settings must not undo it.
            providerChosenHere = true
            provider = effective.provider == .appleOnDevice ? .anthropic : effective.provider
            selectionBox.value = settings.selection(for: provider, vault: vault.id)
        }
        handOver()
    }

    /// The name of the chosen ACP agent as set in the settings.
    public var acpAgentName: String? {
        guard case .acp(let id) = backend else { return nil }
        return acpAgent(id)?.name
    }

    /// Whether the proposal came from the agent's own write request (`fs/write_text_file`), so its summary is the
    /// panel's wording, not the agent's.
    public func isAgentWrite(_ proposal: UUID) -> Bool { acp.agentWrites.contains(proposal) }

    // MARK: Sending

    /// Cancels the turn of the agent: the questions waiting for the user are answered as cancelled and the writes
    /// waiting for approval are rejected (the client does it, the agent ends the turn).
    func cancelACPTurn() {
        guard let run = acp.run else { return }
        Task { await run.client.cancel(session: run.sessionID) }
    }

    func runACP(_ text: String, context: AgentContext, generation turn: Int) async {
        var started: ACPRun?
        var sentHandoff: [HandoffTurn] = []
        var turnsBeforePrompt: Int?
        do {
            let run = try await ensureACPRun(turn: turn, context: context)
            started = run
            // A change of the model or the effort the user just made is applied before the question is sent.
            // (Stop does not wait for the agent to answer it.)
            if let change = acp.configTask { _ = await valueUnlessCancelled { await change.value } }
            guard turn == generation else { return }
            if Task.isCancelled {
                // Stopped while the agent was starting: nothing was sent.
                acp.remote.tracker.reset()
                append(.notice(.cancelled))
                await syncProposals()
                interruptUnfinishedSteps()
                isRunning = false
                runTask = nil
                saveConversation()
                return
            }
            var prompt = run.client.promptBlocks(text: text, context: context)
            // An agent that loaded its session has the conversation: it is sent as text only to a new session.
            if run.isRestored { handoff = [] }
            if let earlier = handoffPrompt {
                prompt.blocks.insert(.text(earlier), at: 0)
                sentHandoff = handoff
                handoff = []
            }
            for path in prompt.skipped { append(.skipped(path: path)) }
            let before = run.endedTurns
            turnsBeforePrompt = before
            beginRemoteTurn()
            let reason = try await run.client.prompt(session: run.sessionID, prompt.blocks)
            await waitForTurnEnd(run, after: before, generation: turn)
            guard turn == generation else { return }
            flushText()
            noteStop(reason)
        } catch {
            guard turn == generation else { return }
            if started == nil { acp.remote.tracker.reset() }  // no prompt went out: nothing to track
            if handoff.isEmpty { handoff = sentHandoff }  // the prompt failed: a retry sends the earlier talk again
            // The updates the agent sent before the error may still be on their way: they belong above the failure, so
            // the failure waits for the end of the turn that the client puts after them.
            if let started, let before = turnsBeforePrompt {
                await waitForTurnEnd(started, after: before, generation: turn)
            }
            guard turn == generation else { return }
            flushText()
            // The prompt ended without `turnEnded`: the changes the server made before it failed still come (settling).
            if let started, started.launched.isRemote { endRemoteTurn() }
            failACP(error, run: started)
            noteTurnFailure()
        }
        guard turn == generation else { return }
        await syncProposals()
        if turn == generation {
            interruptUnfinishedSteps()
            isRunning = false
            runTask = nil
            saveConversation()
        }
    }

    /// `prompt` returns when the agent answered, and the updates of the turn may still be on their way through the
    /// stream: the end of the turn comes after the last of them (`ACPEvent.turnEnded`). There is no time limit: the
    /// client puts `turnEnded` into the stream before `prompt` returns, so it comes unless the stream ends first (the
    /// agent is gone, the conversation was reset). A limit would end the turn before its last updates were handled
    /// (on a slow machine), and they would land in the transcript after the turn was over.
    private func waitForTurnEnd(_ run: ACPRun, after count: Int, generation turn: Int) async {
        while run.endedTurns == count, !run.eventsFinished, acp.run === run, turn == generation {
            // A cancelled task would make `Task.sleep` throw at once and the loop would hold the main actor (and with
            // it the handler of the very event it waits for), so the pause runs in a task of its own.
            await Task { try? await Task.sleep(for: .milliseconds(5)) }.value
        }
    }

    private func noteStop(_ reason: ACPStopReason) {
        switch reason {
        case .cancelled: append(.notice(.cancelled))
        case .maxTokens: append(.notice(.outputLimit))
        case .maxTurnRequests: append(.notice(.turnLimit))
        case .refusal: append(.notice(.refusal))
        case .endTurn, .other: break
        }
    }

    // MARK: Starting and ending the agent

    /// The run that takes the next message, `nil` when a new one has to be started (a remote run whose settings changed
    /// is ended, and so is one whose copy of the vault on the server is out of date).
    private func reusableACPRun(turn: Int, context: AgentContext) async throws -> ACPRun? {
        guard let run = acp.run else { return nil }
        if !(run.launched.isRemote && remoteEndpointDiffers) {
            try await refreshRemoteSnapshot(run, context: context, turn: turn)
            if acp.run === run { return run }
            guard turn == generation, !isShutDown else { throw CancellationError() }
            return nil
        }
        // Never talk to the server of the old settings (`applySettings` ends such a run first; this is the net below
        // it): the run is replaced by one made to the current ones.
        conversation?.acpResume = nil
        endACPConversation()
        return nil
    }

    /// The running agent of the conversation, started on the first message: the process, `initialize` and
    /// `session/new` with the working directory of the vault and the MCP server of Note62.
    private func ensureACPRun(turn: Int, context: AgentContext, attempt: Int = 0) async throws -> ACPRun {
        if let run = try await reusableACPRun(turn: turn, context: context) { return run }
        let launched = try await launchACPAgent(context: context, turn: turn)
        guard turn == generation, !isShutDown else {
            // The conversation was reset (or the window closed) while the agent was starting: nothing uses it.
            await launched.terminate()
            throw CancellationError()
        }
        let excluded = effective.excludedFolders
        let proposals = ProposalStore(vault: vault, excludedFolders: excluded)
        let runID = UUID()
        let bridge = ACPPermissionBridge(model: self, runID: runID)
        var configuration = ACPClientConfiguration()
        let allowsWrites = effective.permission.allowsProposals
        configuration.allowsWrites = allowsWrites
        configuration.isRemote = launched.isRemote
        let client = ACPClient(
            transport: launched.transport, access: AgentNoteAccess(vault: vault, excludedFolders: excluded),
            proposals: proposals, permissionHandler: bridge, configuration: configuration)
        let events = client.events
        var restart = false
        do {
            let capabilities = try await client.initialize().capabilities
            var session: ACPSessionID
            let resumed = await resumedACPSession(client: client, capabilities: capabilities)
            var isRestored = resumed != nil
            if let resumed {
                // The agent kept the conversation (docs/08, "Historie konverzací").
                session = resumed
            } else {
                session = try await newACPSession(client: client, capabilities: capabilities)
            }
            guard turn == generation, !isShutDown else { throw CancellationError() }
            if let resumed {
                // `session/load` can take seconds: another window may have encrypted the conversation meanwhile. The loaded
                // session holds its text, so it is not used; a new session of the same agent starts (a clean context)
                // and the process, which only forgets the old session by its own rules, is not restarted.
                adoptSealingByAnotherWindow(endingTurn: false)
                if conversation?.acpResume != resumed {
                    session = try await newACPSession(client: client, capabilities: capabilities)
                    isRestored = false
                    guard turn == generation, !isShutDown else { throw CancellationError() }
                }
            } else {
                // No session was loaded, but the text that is handed over from the conversation is as much of it:
                // another window may have protected a note it quotes while the session was being made.
                adoptSealingByAnotherWindow(endingTurn: false)
            }
            guard turn == generation, !isShutDown else { throw CancellationError() }
            guard excluded == effective.excludedFolders, allowsWrites == effective.permission.allowsProposals,
                !(launched.isRemote && remoteTargetDiffers), !(launched.isRemote && remoteCopyOutdated && attempt < 2)
            else {
                // The excluded folders or the permission changed while the agent was starting. `applySettings()` cannot see a run that
                // is not published yet, so this one (with the old restrictions) is dropped and started again.
                restart = true
                throw CancellationError()
            }
            let run = ACPRun(
                id: runID, client: client, launched: launched, sessionID: session, proposals: proposals,
                excludedFolders: excluded, allowsWrites: allowsWrites, isRestored: isRestored)
            conversation?.acpSessionID = session
            // Cards that were restored from the history belong to another session unless this one is that session: the
            // IDs of the tools of a new session are not theirs.
            cardScopeStart = isRestored ? 0 : entries.count
            conversation?.acpResume = nil
            run.eventTask = Task { [weak self, weak run] in
                defer { run?.eventsFinished = true }
                for await event in events {
                    guard let self, let run else { return }
                    await acpEventGate?(event)
                    handleACP(event, run: run)
                }
            }
            acp.run = run
            if case .acp(let agent) = backend {
                // Stop does not wait for the agent to answer the remembered choices: the run is dropped.
                let options = await valueUnlessCancelled {
                    await self.prepareACPOptions(
                        client: client, session: session, agent: agent, isRestored: isRestored)
                }
                await acp.optionsGate?()
                try announce(options ?? [], of: run, turn: turn)
            }
            return run
        } catch {
            await client.shutdown()
            await launched.terminate()
            if restart, turn == generation, !isShutDown {
                return try await ensureACPRun(turn: turn, context: context, attempt: attempt + 1)
            }
            throw error
        }
    }

    /// Announces the options prepared for a run, unless the run is no longer the one of the panel.
    ///
    /// Setting the remembered choices can take a while: the conversation may have been reset or another agent chosen
    /// meanwhile. The options of this session are then nobody's, and announcing them would also save them as the
    /// offer of the agent that is selected now.
    private func announce(_ options: [ACPConfigOption], of run: ACPRun, turn: Int) throws {
        guard turn == generation, !isShutDown, !Task.isCancelled, acp.run === run else {
            if acp.run === run {
                acp.run = nil
                run.eventTask?.cancel()
            }
            throw CancellationError()
        }
        announceACPOptions(options)
    }

    private func newACPSession(client: ACPClient, capabilities: ACPAgentCapabilities) async throws -> ACPSessionID {
        do {
            return try await client.newSession(mcpServers: acpMCPServers(capabilities))
        } catch ACPError.unsupported {
            // The agent cannot connect to this kind of MCP server: it works without it.
            return try await client.newSession(mcpServers: [])
        }
    }

    /// Ends the agent of the conversation: the process is stopped, what waits for the user is answered as cancelled.
    func endACPConversation() {
        endRemoteConversation()
        for wait in acp.permissionWaits.values { wait.resume(returning: .cancelled) }
        acp.permissionWaits = [:]
        acp.earlyCancelled = []
        acp.agentWrites = []
        acp.lastProposals = nil
        resetACPOptions()
        acp.configTask = nil
        guard let run = acp.run else { return }
        acp.run = nil
        run.eventTask?.cancel()
        Task {
            await run.client.shutdown()
            await run.launched.terminate()
        }
    }

    // MARK: Failures

    private func failACP(_ error: any Error, run: ACPRun?) {
        if error is CancellationError { return }
        if let issue = remoteIssue(of: error, run: run) {
            append(.failure(.remoteLink(issue)))
            return
        }
        if case .launchFailed = error as? ACPError, isSandboxed {
            append(.failure(.acpSandboxed))
            return
        }
        if error as? ACPPanelError == .agentMissing {
            append(.failure(.acpAgentMissing))
            return
        }
        switch error as? ACPError {
        case .launchFailed(let message)?:
            append(.failure(.acpLaunch(message)))
        case .disconnected(let reason)?:
            reportDisconnect(run: run, reason: reason)
        default:
            append(.failure(.other(Self.describe(error))))
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? ACPError)?.description ?? (error as NSError).localizedDescription
    }

    /// The agent exited or the connection broke: shown once, with the end of its error output.
    private func reportDisconnect(run: ACPRun?, reason: String) {
        if let run, run.launched.isRemote {
            remoteConnectionLost(run: run)
            return
        }
        if let run {
            guard !run.failureShown else { return }
            run.failureShown = true
        }
        let tail = run?.launched.errorTail().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        append(.failure(.acpDisconnected(tail.isEmpty ? reason : String(tail.suffix(600)))))
    }

    // MARK: Events of the agent

    private func handleACP(_ event: ACPEvent, run: ACPRun) {
        guard acp.run === run, !isShutDown else { return }
        switch event {
        case .update(_, let update):
            handleUpdate(update)
        case .quota(_, let update):
            recordQuota(update)
        case .noteRead(_, let path):
            recordEvidence([path])
        case .proposalCreated(_, let proposal):
            flushText()
            recordProposal(proposal)
            acp.agentWrites.insert(proposal.id)
            append(.proposal(proposal, problem: nil, isBusy: false))
        case .externalChange(let change):
            flushText()
            noteExternalChange(change)
        case .turnEnded:
            run.endedTurns += 1
            if run.launched.isRemote { endRemoteTurn() }
        case .diagnostic:
            break
        case .disconnected(let error):
            acp.run = nil
            resetACPOptions()
            acp.lastProposals = run.proposals
            Task { await run.launched.terminate() }
            let reason = (error as ACPError).description
            // A running turn reports it itself (its call to the agent fails); without one, it is shown here.
            // A remote one also when the prompt was answered already and the turn is being finished: nothing throws then.
            if !isRunning || run.launched.isRemote { reportDisconnect(run: run, reason: reason) }
            Task { await syncProposals() }
        }
    }

    private func handleUpdate(_ update: ACPSessionUpdate) {
        switch update {
        case .agentMessageChunk(let content):
            if case .text(let text) = content { enqueueText(text) }
        case .toolCall(let call), .toolCallUpdate(let call):
            flushText()
            upsertToolCard(mappedToolCall(call))
        case .plan(let entries):
            flushText()
            setPlan(entries)
        case .configOptions(let options):
            announceACPOptions(options)
        case .usage(let update):
            recordQuota(update)
        case .userMessageChunk, .agentThoughtChunk, .other:
            break
        }
    }

    private func upsertToolCard(_ call: ACPToolCall) {
        // Only the cards of this agent: another one (before the divider of a switch) may use the same IDs.
        let start = max(currentAgentStart, cardScopeStart)
        let existing = entries.indices.last { index in
            index >= start
                && { if case .toolCall(let card) = entries[index].kind { card.id == call.id } else { false } }()
        }
        var card: AgentToolCard
        if let existing, case .toolCall(let previous) = entries[existing].kind {
            card = previous
        } else {
            card = AgentToolCard(id: call.id, title: "", kind: .other, status: .pending, detail: nil, paths: [])
        }
        if let title = call.title ?? call.name, !title.isEmpty { card.title = Self.display(title, root: vault.rootURL) }
        if let name = call.name { card.name = name }
        if let kind = call.kind { card.kind = AgentToolCard.Kind(kind) }
        card.status = Self.status(after: call.status, current: card.status)
        if let locations = call.locations {
            card.paths = locations.compactMap { Self.relativePath($0.path, root: vault.rootURL) }
            card.locations = locations.map(\.path)
        }
        let visibility = stepVisibility()
        let known = card.step
        let wasUnsafe = card.rawUnsafe
        if let input = call.rawInput {
            // What the arguments hold beyond what the line needs (the text of a note that is written) is not kept.
            card.rawUnsafe = card.rawUnsafe || !AgentStepDescriber.isSafeInput(input, visibility: visibility)
            card.rawInput = AgentStepDescriber.trimmed(input)
        }
        let step = refreshedStep(of: card, known: known, wasUnsafe: wasUnsafe, visibility: visibility)
        card.step = step
        let touched = evidence(of: card, input: card.rawInput ?? call.rawInput, step: step)
        card.evidenceUnknown = touched.unknown
        recordEvidence(touched.named)
        if card.rawUnsafe || step.isProtected { card.rawInput = nil }
        card.input = step.showsInput ? Self.inputDetail(of: card, root: vault.rootURL) : nil
        if !step.showsOutput {
            card.detail = nil
        } else if let content = call.content, let detail = Self.detail(of: content, root: vault.rootURL) {
            card.detail = detail
        }
        if let existing {
            entries[existing].kind = .toolCall(card)
            // A card that finished is a change of the conversation, whether or not it names a note.
            scheduleHistorySave()
        } else {
            append(.toolCall(card))
        }
    }

    /// A text of the agent with the paths shortened: a file of the vault is shown relative to it
    /// (`Journal/2026-12-12.md`), the home folder as `~` (so a file outside the vault shows with `~/`).
    static func display(_ text: String, root: URL) -> String {
        let base = root.standardizedFileURL.path
        var result = text.replacingOccurrences(of: base + "/", with: "")
        result = result.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        return result
    }

    /// The path in the vault for an absolute path of the agent (`nil` for anything outside it).
    static func relativePath(_ path: String, root: URL) -> String? {
        let parts = VaultPath.components(path)
        let base = VaultPath.components(root.standardizedFileURL.path)
        guard path.hasPrefix("/"), parts.count > base.count, Array(parts.prefix(base.count)) == base else {
            return nil
        }
        return parts.dropFirst(base.count).joined(separator: "/")
    }

    private func setPlan(_ plan: [ACPPlanEntry]) {
        let items = plan.map { entry in
            AgentPlanItem(
                content: entry.content,
                status: entry.status == "completed"
                    ? .completed : entry.status == "in_progress" ? .inProgress : .pending)
        }
        let turnStart = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? -1
        if let existing = entries.indices.last(where: { $0 > turnStart && isPlan(entries[$0]) }) {
            entries[existing].kind = .plan(items)
        } else if !items.isEmpty {
            append(.plan(items))
        }
    }

    private func isPlan(_ entry: AgentChatEntry) -> Bool {
        if case .plan = entry.kind { true } else { false }
    }

    // MARK: Changes outside ACP

    private func noteExternalChange(_ change: ACPExternalChange) {
        let paths = change.paths.filter { path in
            let parts = VaultPath.components(path)
            // Not the index folder, and not the temporary file of an atomic write (`Name.md.sb-1a2b-c3d4`).
            return !parts.contains { $0.lowercased() == ".note62" } && !(parts.last?.contains(".sb-") ?? false)
        }
        guard !paths.isEmpty || change.needsRescan else { return }
        let turnStart = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? -1
        let existing = entries.indices.last { index in
            index > turnStart && { if case .externalChanges = entries[index].kind { true } else { false } }()
        }
        if let existing, case .externalChanges(let known, let rescan) = entries[existing].kind {
            let merged = known + paths.filter { !known.contains($0) }
            entries[existing].kind = .externalChanges(paths: merged, rescan: rescan || change.needsRescan)
        } else {
            append(.externalChanges(paths: paths, rescan: change.needsRescan))
        }
    }

    // MARK: Permission cards

    fileprivate func cardIndex(_ id: UUID) -> Int? {
        entries.firstIndex { if case .permission(let card) = $0.kind { card.id == id } else { false } }
    }

    func registerPermission(
        id: UUID, request: ACPPermissionRequest, runID: UUID,
        continuation: CheckedContinuation<ACPPermissionDecision, Never>
    ) {
        guard acp.run?.id == runID, !isShutDown, acp.earlyCancelled.remove(id) == nil else {
            continuation.resume(returning: .cancelled)
            return
        }
        flushText()
        let call = request.toolCall
        let options = request.options.map { option -> AgentPermissionCard.Option in
            let allows = option.kind == .allowOnce || option.kind == .allowAlways
            return AgentPermissionCard.Option(id: option.id, name: option.name, allows: allows)
        }
        acp.permissionWaits[id] = continuation
        append(
            .permission(
                AgentPermissionCard(
                    id: id, title: call.title ?? call.name ?? "", kind: AgentToolCard.Kind(call.kind), options: options,
                    state: .pending)))
    }

    /// The user chose one of the options the agent offered.
    public func answerPermission(_ card: UUID, option: String) {
        guard let index = cardIndex(card), case .permission(var value) = entries[index].kind,
            value.options.contains(where: { $0.id == option })
        else { return }
        guard let continuation = acp.permissionWaits.removeValue(forKey: card) else { return }
        value.state = .chosen(optionID: option)
        entries[index].kind = .permission(value)
        continuation.resume(returning: .selected(optionID: option))
    }

    /// The question was cancelled (the turn was cancelled, the agent went away): the card shows it.
    func resolvePermission(id: UUID, with decision: ACPPermissionDecision) {
        guard let continuation = acp.permissionWaits.removeValue(forKey: id) else {
            // The cancel came before the card was registered.
            if cardIndex(id) == nil { acp.earlyCancelled.insert(id) }
            return
        }
        if let index = cardIndex(id), case .permission(var card) = entries[index].kind {
            card.state = .cancelled
            entries[index].kind = .permission(card)
        }
        continuation.resume(returning: decision)
    }

    // MARK: Proposals

    /// Shows what became of proposals the agent's client resolved itself (a cancelled turn, an agent that is gone).
    func syncProposals() async {
        guard let store = activeProposals else { return }
        for entry in entries {
            guard case .proposal(let proposal, let problem, let busy) = entry.kind, proposal.status == .pending,
                let fresh = await store.proposal(id: proposal.id), fresh.status != .pending,
                let index = proposalIndex(proposal.id)
            else { continue }
            entries[index].kind = .proposal(fresh, problem: problem, isBusy: busy)
        }
    }
}

/// What goes wrong before a conversation with an ACP agent starts.
enum ACPPanelError: Error, Equatable {
    case agentMissing
}
