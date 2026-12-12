import AgentKit
import Foundation
import IndexKit
import IntelligenceKit
import Observation
import VaultKit

/// The view model of the agent panel (docs/08, docs/09): the conversation with its streamed answers, the context
/// chips, the cancelling of a turn, the new conversation and the approval of proposals. The work is done by
/// `AgentSession` and `ProposalStore` of AgentKit, this class only keeps what the panel shows.
@MainActor
@Observable
public final class AgentPanelModel {
    /// Makes the provider for a model ID. It is asked for every request, so a model changed in the settings
    /// applies to the next message without ending the conversation.
    public typealias ProviderFactory = @Sendable (_ model: String, _ secrets: any SecretStore) -> any AgentProvider
    /// Makes the provider of a choice (with the model and the address of the settings); `nil` when the build has
    /// none (the model of the device without `IntelligenceKit`). It is asked for every request, like
    /// ``ProviderFactory``.
    public typealias ProviderBuilder =
        @Sendable (_ selection: ProviderSelection, _ secrets: any SecretStore) -> (any AgentProvider)?

    public internal(set) var entries: [AgentChatEntry] = []
    /// What is typed in the composer.
    public var draft = ""
    public internal(set) var isRunning = false
    /// The tokens of the conversation so far.
    public internal(set) var usage = TokenUsage()
    /// The open note and its selection as last read.
    public private(set) var context = AgentComposerContext()

    /// The conversations of the history (the open one is not in it), newest first; `refreshHistory()` reads them.
    public internal(set) var historyItems: [AgentHistoryItem] = []

    /// Which agent the conversation talks to: the direct API or an ACP agent of the settings.
    public internal(set) var backend: AgentBackend
    /// The provider of the direct API (used while `backend` is `.api`). It starts as the one of the settings.
    public internal(set) var provider: ProviderChoice

    @ObservationIgnored let vault: Vault
    @ObservationIgnored let indexProvider: @MainActor () -> VaultIndex?
    @ObservationIgnored private let contextSource: @MainActor () -> AgentComposerContext
    @ObservationIgnored let willSend: @MainActor (_ path: String?) -> Bool
    /// The notes and folders protected by a password now (the session's `protectedPaths`).
    @ObservationIgnored let protectedPaths: @MainActor () -> Set<String>
    /// The language model of this device (a fake in tests).
    @ObservationIgnored let onDevice: any OnDeviceModel
    /// Where the proposals of quick actions live (they need no index and no conversation with a model).
    @ObservationIgnored var quickProposals: ProposalStore?
    /// The excluded folders `quickProposals` was made with.
    @ObservationIgnored var quickExcludedFolders: [String] = []
    @ObservationIgnored let settings: AgentSettingsModel
    @ObservationIgnored let acpLauncher: ACPAgentLauncher
    @ObservationIgnored let isSandboxed: Bool
    @ObservationIgnored let acpMCPServers: @MainActor (ACPAgentCapabilities) -> [ACPMCPServer]
    @ObservationIgnored var acp = ACPState()
    /// What the lines of the steps keep between two drawings (see `AgentPanelModel+Steps`).
    @ObservationIgnored var stepCache = StepCache()
    @ObservationIgnored var changesTask: Task<Void, Never>?
    @ObservationIgnored let makeProvider: ProviderBuilder
    @ObservationIgnored let selectionBox: SelectionBox
    /// The user picked a provider in this panel, so a change of the default in the settings does not move it.
    @ObservationIgnored var providerChosenHere = false

    @ObservationIgnored let historyConfig: AgentHistoryConfiguration?
    /// The files of the history; `nil` without a history or when its folder cannot be made.
    @ObservationIgnored var historyStore: AgentHistoryStore?
    /// The record of the open conversation: made with its first message, `nil` for a conversation opened for reading only.
    @ObservationIgnored var conversation: ConversationState?
    /// A conversation of the history that is shown but not continued (the excluded folders changed since it was saved):
    /// the next message starts a new conversation.
    @ObservationIgnored var viewingOnly = false
    @ObservationIgnored var historySaveTask: Task<Void, Never>?
    /// What was protected when the history was last checked for conversations that hold the text of a protected note.
    @ObservationIgnored var lastReconciled: Set<String>?
    @ObservationIgnored var historyObservers: [() -> Void] = []
    static let historySaveInterval: Duration = .seconds(2)

    @ObservationIgnored var built: Built?
    /// What was said before the person switched to another agent: the new agent gets it as context with its first
    /// message and it is cleared then.
    @ObservationIgnored var handoff: [HandoffTurn] = []
    /// The excluded folders that applied when the agent first put something into the transcript: it holds text read
    /// under them, so a change of the folders ends the conversation (the same protection a running session has), also
    /// when no session is alive. `nil` until then (what the person typed is theirs).
    @ObservationIgnored var transcriptExcluded: [String]?
    /// What was protected by a password when the conversation began: a note protected since may have been read (and
    /// quoted) before, so the conversation ends (docs/16).
    @ObservationIgnored var transcriptProtected: Set<String>?
    @ObservationIgnored var runTask: Task<Void, Never>?
    /// Changes with every new conversation; a turn of an older one does not touch the entries any more.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var cancelRequested = false
    @ObservationIgnored var isShutDown = false
    @ObservationIgnored var nextID = 0
    /// Text that arrived and is not in `entries` yet: the answer is shown at most every `flushInterval`, not for
    /// every piece the stream delivers (each change redraws the transcript).
    @ObservationIgnored var pendingText = ""
    @ObservationIgnored var flushTask: Task<Void, Never>?
    /// How many times streamed text was written to `entries` (tests check that the pieces are batched).
    @ObservationIgnored private(set) var textUpdates = 0
    /// Test hook: awaited before each event of an ACP agent is handled (lets a test hold the stream back).
    @ObservationIgnored var acpEventGate: (@MainActor (ACPEvent) async -> Void)?
    static let flushInterval: Duration = .milliseconds(60)
    /// What the user took off the chips (the note, or the text of the selection), until it changes.
    private var dismissedNote: String?
    private var dismissedSelection: AgentContext.Selection?

    struct Built {
        let session: AgentSession
        let proposals: ProposalStore
        let excludedFolders: [String]
        /// Whether the session was built with the tools that propose changes (the permission level then).
        let allowsProposals: Bool
        let index: VaultIndex
    }

    /// - Parameters:
    ///   - indexProvider: the index of the vault (`nil` while it is not ready).
    ///   - context: the open note and its selection.
    ///   - willSend: runs before a message is sent (`path` is `nil`) and before a proposal for `path` is approved:
    ///     the open note is written and it returns whether the file is now what the editor shows (the agent and the
    ///     check of the proposal read the file). Nothing happens when it returns `false`.
    ///   - providerFactory: how the Claude provider is made; the default is the Claude API with the key of the
    ///     settings.
    ///   - providerBuilder: how the provider of any choice is made (it wins over `providerFactory`); the default
    ///     builds the providers of the direct API and has none for the model of the device.
    ///   - onDevice: the model of this device (Apple Foundation Models by default).
    ///   - acpLauncher: how an ACP agent is started; the default starts a process (a Mac outside the sandbox).
    ///   - isSandboxed: the build runs in the App Sandbox and cannot start agents (ADR 0004).
    ///   - mcpServers: the MCP servers handed to the agent in `session/new` (the MCP server of Note62, docs/08); it gets the capabilities the agent
    ///     reported in `initialize`.
    ///   - vaultChanges: what the watcher of the vault reports; the changes the agent made with its own tools are
    ///     found in it while a turn runs.
    public init(
        vault: Vault, settings: AgentSettingsModel, indexProvider: @escaping @MainActor () -> VaultIndex?,
        context: @escaping @MainActor () -> AgentComposerContext = { AgentComposerContext() },
        willSend: @escaping @MainActor (_ path: String?) -> Bool = { _ in true },
        providerFactory: ProviderFactory? = nil, providerBuilder: ProviderBuilder? = nil,
        onDevice: any OnDeviceModel = SystemOnDeviceModel.make(),
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system,
        isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { _ in [] },
        vaultChanges: AsyncStream<[VaultChange]>? = nil,
        protectedPaths: @escaping @MainActor () -> Set<String> = { [] },
        history: AgentHistoryConfiguration? = nil
    ) {
        self.protectedPaths = protectedPaths
        historyConfig = history
        historyStore = history.map { AgentHistoryStore(directory: $0.directory) }
        self.onDevice = onDevice
        self.vault = vault
        self.settings = settings
        self.indexProvider = indexProvider
        contextSource = context
        self.willSend = willSend
        makeProvider =
            providerBuilder ?? { selection, secrets in
                if selection.choice == .anthropic, let providerFactory {
                    return providerFactory(selection.model ?? ClaudeConfiguration.defaultModel, secrets)
                }
                return selection.makeRemoteProvider(secrets: secrets)
            }
        let start = settings.settings(for: vault.id)
        provider = start.provider
        selectionBox = SelectionBox(settings.selection(for: start.provider, vault: vault.id))
        self.acpLauncher = acpLauncher
        self.isSandboxed = isSandboxed
        acpMCPServers = mcpServers
        backend = AgentBackend.initial(start)
        watchSettings()
        if let vaultChanges { forwardVaultChanges(vaultChanges) }
        startHistory()
    }

    /// Applies a change of the settings whenever it happens, whether or not the panel is on screen: a turn that
    /// runs while the panel is hidden must not go on with the folders that are excluded now.
    private func watchSettings() {
        guard !isShutDown else { return }
        withObservationTracking {
            _ = settings.settings
            _ = settings.overrideRevision
            _ = protectedPaths()
            _ = historyConfig?.lockState()
        } onChange: { [weak self] in
            // `onChange` runs before the value is set, so the change is applied right after it.
            Task { @MainActor [weak self] in
                guard let self, !isShutDown else { return }
                applySettings()
                watchSettings()
            }
        }
    }

    /// Cancels the running turn (the model is dropped with its window).
    public func shutdown() {
        stopHistory()
        isShutDown = true
        generation += 1
        discardPendingText()
        runTask?.cancel()
        changesTask?.cancel()
        isRunning = false
        endACPConversation()
    }

    // MARK: State

    public var availability: AgentAvailability {
        if case .acp(let id) = backend {
            if acpAgent(id) == nil { return .acpAgentMissing }
            return isSandboxed ? .acpSandboxed : .ready
        }
        if backend == .onDevice {
            if case .unavailable(let reason) = onDevice.availability { return .onDeviceUnavailable(reason) }
            return indexProvider() == nil ? .needsIndex : .ready
        }
        if let kind = provider.kind, kind.requiresAPIKey {
            switch settings.keyState(for: kind) {
            case .missing, .unavailable: return .needsAPIKey
            case .unknown, .stored: break
            }
        }
        return indexProvider() == nil ? .needsIndex : .ready
    }

    public var canSend: Bool {
        !isRunning && availability == .ready && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The note and the selection the next message carries, as the chips show them: only what the agent may see
    /// (a locked or excluded note is not attached, so it has no chip) and what the user did not take off.
    public var attachedContext: AgentContext {
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        var attached = AgentContext()
        if let note = context.note, access.canUse(note), note != dismissedNote { attached.currentNote = note }
        if let selection = context.selection, selection != dismissedSelection {
            if !selection.text.isEmpty && access.canUse(selection.path) { attached.selection = selection }
        }
        return attached
    }

    /// Reads the open note and its selection (the view calls it a few times a second: the editor does not report
    /// a changed selection).
    public func refreshContext() {
        let fresh = contextSource()
        // A dismissal lasts until the note (or the selection) changes: coming back to the same note or selecting
        // the same text again attaches it again.
        if fresh.note != dismissedNote { dismissedNote = nil }
        if fresh.selection != dismissedSelection { dismissedSelection = nil }
        if fresh != context { context = fresh }
    }

    public func dismissNoteChip() { dismissedNote = context.note }
    public func dismissSelectionChip() { dismissedSelection = context.selection }

    // MARK: Sending

    /// Sends the draft with the context. Does nothing while a turn runs, without a key or an index, or with an
    /// empty draft.
    public func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        applySettings()
        // A conversation that was opened for reading only is not continued: this message starts a new one.
        if viewingOnly { resetConversation(notice: nil) }
        refreshContext()
        guard willSend(nil) else {
            append(.notice(.noteNotSaved))
            return
        }
        let attached = attachedContext
        if case .acp = backend {
            sendACP(text, attached: attached)
            return
        }
        let session: AgentSession
        do {
            session = try prepareSession()
        } catch {
            return
        }
        draft = ""
        cancelRequested = false
        append(
            .user(
                text: text, note: attached.currentNote, selectionCharacters: attached.selection?.text.count))
        recordContext(attached)
        isRunning = true
        let turn = generation
        runTask = Task { [weak self] in
            await self?.run(text, context: attached, session: session, generation: turn)
        }
    }

    /// Cancels the running turn. What had arrived stays on screen, the history of the conversation is as it was
    /// before the turn.
    public func cancel() {
        guard isRunning else { return }
        cancelRequested = true
        runTask?.cancel()
        if let session = built?.session { Task { await session.cancel() } }
        cancelACPTurn()
    }

    /// Ends the conversation: a running turn is cancelled, the pending proposals are rejected (nothing was
    /// written), and the next message starts a new conversation.
    public func newConversation() {
        resetConversation(notice: nil)
    }

    /// Makes the settings take effect: a changed list of excluded folders starts a new conversation, because the
    /// old one may hold text from folders that are excluded now. The model and the key apply to the next request.
    public func applySettings() {
        reconcileHistory()
        closeLockedConversationIfLocked()
        if !providerChosenHere, provider != effective.provider, backend == .api || backend == .onDevice {
            // The default changed in the settings and nobody chose here: the panel follows it.
            resetConversation(notice: nil)
            provider = effective.provider
            backend = provider == .appleOnDevice ? .onDevice : .api
        }
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
        if case .acp(let id) = backend, acpAgent(id) == nil {
            // The agent was removed: its conversation is gone with it, the panel is back at the API.
            backend = .api
            resetConversation(notice: nil)
            return
        }
        if let run = acp.run, run.excludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
            return
        }
        if let run = acp.run, run.allowsWrites != effective.permission.allowsProposals {
            resetConversation(notice: entries.isEmpty ? nil : .permissionChanged)
            return
        }
        if quickProposals != nil, quickExcludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
            return
        }
        if endStaleTranscript() { return }
        guard let built else { return }
        if built.excludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
        } else if built.allowsProposals != effective.permission.allowsProposals {
            resetConversation(notice: entries.isEmpty ? nil : .permissionChanged)
        }
    }

    /// Ends what runs and drops the sessions, but keeps what is on screen.
    func stopConversation() {
        flushText()
        generation += 1
        discardPendingText()
        endACPConversation()
        runTask?.cancel()
        runTask = nil
        interruptUnfinishedSteps()
        isRunning = false
        cancelRequested = false
        if let old = built {
            Task {
                await old.session.cancel()
                await old.session.reset()
                for proposal in await old.proposals.pending { try? await old.proposals.reject(id: proposal.id) }
            }
        }
        built = nil
        if let quick = quickProposals {
            quickProposals = nil
            Task { for proposal in await quick.pending { try? await quick.reject(id: proposal.id) } }
        }
    }

    func resetConversation(notice: AgentNotice?) {
        stopConversation()
        // What was said stays in the history (nothing is deleted); the next message starts a new record.
        saveConversation()
        conversation = nil
        viewingOnly = false
        handoff = []
        transcriptExcluded = nil
        transcriptProtected = nil
        dismissedNote = nil
        dismissedSelection = nil
        entries = []
        stepCache = StepCache()
        usage = TokenUsage()
        if let notice { append(.notice(notice)) }
    }

    private func run(_ text: String, context: AgentContext, session: AgentSession, generation turn: Int) async {
        do {
            let stream = await session.send(text, context: context)
            for try await event in stream {
                guard turn == generation else { return }
                handle(event)
            }
            guard turn == generation else { return }
            flushText()
            if cancelRequested { append(.notice(.cancelled)) }
        } catch {
            guard turn == generation else { return }
            flushText()
            fail(error)
        }
        // A cancelled turn ends its stream at once, but the session is busy until the turn itself has exited (a
        // tool may still wait for the index): another message is refused until then.
        await session.waitUntilIdle()
        if turn == generation {
            interruptUnfinishedSteps()
            isRunning = false
            runTask = nil
            saveConversation()
        }
    }

    func fail(_ error: any Error) {
        if (error as? AgentError) == .cancelled || error is CancellationError {
            append(.notice(.cancelled))
            return
        }
        let failure = AgentFailure(error)
        if failure == .missingAPIKey, let kind = provider.kind { Task { await settings.refreshKey(for: kind) } }
        append(.failure(failure))
    }

    private func handle(_ event: AgentEvent) {
        if case .textDelta(let delta) = event {
            enqueueText(delta)
            return
        }
        flushText()
        switch event {
        case .textDelta: break
        case .toolCallStarted(let name):
            append(.tool(name: name, isFinished: false, isError: false))
        case .toolCallInput(let name, let input):
            noteToolInput(name: name, input: input)
        case .toolCallFinished(let name, let isError):
            if let index = firstUnfinishedTool(name, withoutStep: false) {
                entries[index].kind = .tool(name: name, isFinished: true, isError: isError)
            }
        case .proposal(let proposal):
            recordProposal(proposal)
            append(.proposal(proposal, problem: nil, isBusy: false))
        case .contentEntered(let paths):
            recordEvidence(paths)
        case .contextSkipped(let path):
            let known = entries.contains { if case .skipped(path) = $0.kind { true } else { false } }
            if !known { append(.skipped(path: path)) }
        case .usage(let total):
            usage = total
        case .finished(let reason):
            noteFinish(reason)
        }
    }

    private func noteFinish(_ reason: StopReason) {
        switch reason {
        case .maxTokens: append(.notice(.outputLimit))
        case .refusal: append(.notice(.refusal))
        default: break
        }
    }

    /// Streamed text waits a moment and is written to `entries` in batches.
    func enqueueText(_ delta: String) {
        pendingText += delta
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: Self.flushInterval)
                guard !Task.isCancelled else { return }
                self?.flushText()
            }
        }
    }

    func flushText() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingText.isEmpty else { return }
        let delta = pendingText
        pendingText = ""
        textUpdates += 1
        scheduleHistorySave()
        if let last = entries.indices.last, case .assistant(let text) = entries[last].kind {
            entries[last].kind = .assistant(text: text + delta)
        } else {
            append(.assistant(text: delta))
        }
    }

    func discardPendingText() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = ""
    }

    func append(_ kind: AgentChatEntry.Kind) {
        if transcriptExcluded == nil { noteTranscriptStart(kind) }
        nextID += 1
        entries.append(AgentChatEntry(id: nextID, kind: kind))
        if case .user = kind { startRecord() }
        scheduleHistorySave()
    }

    // MARK: Proposals

    /// Approves a proposal: the note is written (atomically, and only if it is still what the proposal saw).
    public func approve(_ id: UUID) async {
        // The excluded folders may have changed while the panel was not on screen (nothing watched the settings):
        // a proposal of the old conversation must not be written into a folder that is excluded now.
        applySettings()
        // The store compares the proposal with the file: what was typed in the note must be in the file first.
        if let index = proposalIndex(id), case .proposal(let proposal, _, false) = entries[index].kind {
            guard willSend(proposal.path) else {
                entries[index].kind = .proposal(proposal, problem: .noteNotSaved, isBusy: false)
                return
            }
        }
        await resolve(id) { store in _ = try await store.approve(id: id) }
    }

    public func reject(_ id: UUID) async {
        await resolve(id) { store in try await store.reject(id: id) }
    }

    private func resolve(_ id: UUID, _ action: (ProposalStore) async throws -> Void) async {
        guard let index = proposalIndex(id), case .proposal(_, _, false) = entries[index].kind else { return }
        // The proposal lives in the store of the conversation or in the one of the quick actions.
        var holder = activeProposals
        if await holder?.proposal(id: id) == nil { holder = quickProposals }
        guard let store = holder else { return }
        let turn = generation
        setBusy(id, true)
        var problem: ProposalProblem?
        do {
            try await action(store)
        } catch let error as ProposalError {
            switch error {
            case .notAllowed: problem = .notAllowed
            case .vault(let failure): problem = .writeFailed("\(failure)")
            case .conflict, .alreadyResolved, .unknownProposal: break
            }
        } catch {
            problem = .writeFailed((error as NSError).localizedDescription)
        }
        // The store is the truth: it says whether the proposal is applied, rejected or conflicted.
        guard turn == generation, let fresh = await store.proposal(id: id), turn == generation,
            let position = proposalIndex(id)
        else { return }
        entries[position].kind = .proposal(fresh, problem: problem, isBusy: false)
        // A note the agent created exists now, and its text is in the conversation.
        if fresh.status == .applied { recordProposal(fresh) }
        scheduleHistorySave()
    }

    func proposalIndex(_ id: UUID) -> Int? {
        entries.firstIndex { if case .proposal(let proposal, _, _) = $0.kind { proposal.id == id } else { false } }
    }

    private func setBusy(_ id: UUID, _ busy: Bool) {
        guard let index = proposalIndex(id), case .proposal(let proposal, let problem, _) = entries[index].kind else {
            return
        }
        entries[index].kind = .proposal(proposal, problem: problem, isBusy: busy)
    }
}

/// The provider and model the requests use, readable from the provider's task.
final class SelectionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: ProviderSelection

    init(_ value: ProviderSelection) { current = value }

    var value: ProviderSelection {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// A provider that makes the real one for every request, with the choice that is made at that moment.
struct LiveProvider: AgentProvider {
    let box: SelectionBox
    let secrets: any SecretStore
    let make: AgentPanelModel.ProviderBuilder

    var id: String { box.value.choice.rawValue }

    func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        guard let provider = make(box.value, secrets) else {
            return AsyncThrowingStream {
                $0.finish(throwing: AgentError.malformedResponse("The provider is not available."))
            }
        }
        return provider.respond(to: request)
    }
}

extension AgentPanelModel {
    /// A model for a vault window: the open note and its selection come from the session.
    public convenience init(
        session: VaultSession, settings: AgentSettingsModel, providerFactory: ProviderFactory? = nil,
        providerBuilder: ProviderBuilder? = nil,
        onDevice: any OnDeviceModel = SystemOnDeviceModel.make(),
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system, isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { _ in [] },
        historyDirectory: URL? = nil
    ) {
        self.init(
            vault: session.vault, settings: settings,
            indexProvider: { [weak session] in
                // Only a finished synchronization makes the index complete: the tools read it without waiting.
                session?.indexState == .ready ? session?.index : nil
            },
            context: { [weak session] in
                guard let note = session?.openNote else { return AgentComposerContext() }
                let selection = note.selectedText.map { AgentContext.Selection(path: note.path, text: $0) }
                return AgentComposerContext(note: note.path, selection: selection)
            },
            willSend: { [weak session] path in
                // `saveNow()` only queues the write; the agent reads the file, so the write has to be done.
                guard let note = session?.openNote, path == nil || note.path == path else { return true }
                note.flushNow()
                return !note.isDirty
            }, providerFactory: providerFactory, providerBuilder: providerBuilder, onDevice: onDevice,
            acpLauncher: acpLauncher, isSandboxed: isSandboxed, mcpServers: mcpServers,
            vaultChanges: session.changes(), protectedPaths: { [weak session] in session?.protectedPaths ?? [] },
            history: historyDirectory.map { AgentHistoryConfiguration(session: session, directory: $0) })
    }
}
