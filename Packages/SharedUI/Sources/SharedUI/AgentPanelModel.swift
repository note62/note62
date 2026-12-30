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
    /// Makes the provider of a choice (with the model and the address of the settings); `nil` when there is
    /// none. It is asked for every request, like
    /// ``ProviderFactory``.
    public typealias ProviderBuilder =
        @Sendable (_ selection: ProviderSelection, _ secrets: any SecretStore) -> (any AgentProvider)?

    public internal(set) var entries: [AgentChatEntry] = [] {
        // Any change of the transcript is a change of the conversation (a finished tool, a plan, a card), whichever code
        // made it; only what a restore adds to a conversation that was opened is not.
        didSet { if !isRestoringHistory { scheduleHistorySave() } }
    }
    @ObservationIgnored var isRestoringHistory = false
    /// Where the cards of the tools of the running ACP session begin (earlier ones were restored from the history).
    @ObservationIgnored var cardScopeStart = 0
    /// What is typed in the composer.
    public var draft = ""
    /// Images pasted into the composer, sent with the next message (see `AgentPanelModel+Images`).
    public internal(set) var imageAttachments: [AgentImage] = []
    /// Files of other types attached to the composer (see `AgentPanelModel+Files`), sent with the next message.
    public internal(set) var fileAttachments: [AgentFile] = []
    /// Why the last paste of an image did not attach it, or why the message did not go; shown under the field.
    public internal(set) var imageNotice: String?
    /// What each agent announced about images (`promptCapabilities.image`), learned when it was started.
    var learnedImageSupport: [AgentBackend: (supports: Bool, endpoint: String)] = [:]
    /// Images still being read and converted; a message waits for them (see `AgentPanelModel+Images`).
    public internal(set) var pendingImageIntake = 0
    public internal(set) var isRunning = false
    /// The tokens of the conversation so far.
    public internal(set) var usage = TokenUsage()
    /// The limits the agent of the panel reported (context, cost, windows of a subscription or of the API key); `nil`
    /// until it reports any. They belong to this agent and conversation, so they end with them.
    public internal(set) var quota: AgentQuota?
    /// The open note and its selection as last read.
    public internal(set) var context = AgentComposerContext()

    /// The conversations of the history (the open one is not in it), newest first; `refreshHistory()` reads them.
    public internal(set) var historyItems: [AgentHistoryItem] = []

    /// Which agent the conversation talks to: the direct API or an ACP agent of the settings.
    public internal(set) var backend: AgentBackend
    /// The provider of the direct API (used while `backend` is `.api`). It starts as the one of the settings.
    public internal(set) var provider: ProviderChoice
    /// The conversation of the history that is shown was held with an agent or provider that is not there any more. It
    /// is shown for reading, nothing goes out, and its text is handed to another agent only after the person chooses
    /// one (`selectBackend`, `selectProvider`).
    public internal(set) var recipientGone = false
    /// Whether the ACP agent of the conversation was given the MCP server of Note62 (docs/08): `nil` while no
    /// session has started (and for every other backend). A change of the server in the settings counts from the
    /// next new session, so this is what the running one has.
    public internal(set) var hasNoteTools: Bool? {
        didSet {
            guard (oldValue == nil) != (hasNoteTools == nil) else { return }
            if hasNoteTools == nil {
                mcpConfigurationStale = false
                noteToolsRefused = false
            }
            acpSessionObserver?(hasNoteTools != nil)
        }
    }
    /// The server of the running remote agent gives it the Note62 tools, as its hello said.
    @ObservationIgnored var serverNoteTools = false
    /// The agent of the running session refused the MCP server of Note62 (`noteToolsMissing`).
    var noteToolsRefused = false
    /// The MCP configuration changed after the running session started (docs/08, #872): the session keeps what it was
    /// given, so the panel offers a new conversation. Never set without a session; a new conversation clears it.
    public internal(set) var mcpConfigurationStale = false
    /// What the running session was given: the servers and the capabilities they were chosen for.
    @ObservationIgnored var sessionMCP: (servers: [ACPMCPServer], capabilities: ACPAgentCapabilities)?
    /// Told when an ACP session starts (`true`) and ends (`false`): the settings show their note only while one runs.
    @ObservationIgnored public var acpSessionObserver: (@MainActor (Bool) -> Void)?
    /// The recipient the shown conversation was saved with while `recipientGone`: what is saved, exported and shown as
    /// its agent until the person chooses one, whatever the panel itself has selected.
    @ObservationIgnored var goneRecipient: StoredAgent?

    @ObservationIgnored let vault: Vault
    @ObservationIgnored let indexProvider: @MainActor () -> VaultIndex?
    @ObservationIgnored let contextSource: @MainActor () -> AgentComposerContext
    /// Whether the open note holds text that is not written yet. `willSend` writes it at once, before the watcher of the
    /// vault could tell about the file, so a remote agent's copy of the vault is out of date even if nothing else says so.
    @ObservationIgnored var hasUnsavedEdits: @MainActor () -> Bool = { false }
    @ObservationIgnored let willSend: @MainActor (_ path: String?) -> Bool
    /// The notes and folders protected by a password now (the session's `protectedPaths`).
    @ObservationIgnored let protectedPathsSource: @MainActor () -> Set<String>
    /// `protectedPathsSource()` as it was last read (see `cachedProtectedPaths()`).
    @ObservationIgnored var protectedCache: Set<String>?
    /// How many times the tree was walked for `cachedProtectedPaths()` (tests check it stays small).
    @ObservationIgnored var protectedReads = 0
    /// Where the proposals of quick actions live (they need no index and no conversation with a model).
    @ObservationIgnored var quickProposals: ProposalStore?
    /// The excluded folders `quickProposals` was made with.
    @ObservationIgnored var quickExcludedFolders: [String] = []
    /// The excluded folders the `AGENTS.md` block of the vault was last brought in line with (`nil`: not yet).
    @ObservationIgnored var syncedExcludedFolders: [String]?
    @ObservationIgnored let settings: AgentSettingsModel
    /// The time stamped on the reports of limits (tests set a fixed one).
    @ObservationIgnored var clock: @MainActor () -> Date = { Date() }
    @ObservationIgnored let acpLauncher: ACPAgentLauncher
    @ObservationIgnored let isSandboxed: Bool
    @ObservationIgnored let acpMCPServers: @MainActor (ACPAgentCapabilities) -> [ACPMCPServer]
    @ObservationIgnored var acp = ACPState()
    /// The check for a newer version of the ACP agent (#813). `nil` (the default, so tests never reach the network)
    /// means no check; the application sets one.
    @ObservationIgnored public var updateChecker: ACPAgentUpdateChecker?
    /// The card "Agent update available": a newer version of the local npm agent of the conversation.
    public internal(set) var agentUpdate: ACPAgentUpdateNotice?
    @ObservationIgnored var updateTask: Task<Void, Never>?
    /// What the lines of the steps keep between two drawings (see `AgentPanelModel+Steps`).
    @ObservationIgnored var stepCache = StepCache()
    @ObservationIgnored var changesTask: Task<Void, Never>?
    @ObservationIgnored let makeProvider: ProviderBuilder
    @ObservationIgnored let selectionBox: SelectionBox
    /// The user picked a provider in this panel, so a change of the default in the settings does not move it.
    @ObservationIgnored var providerChosenHere = false
    /// The agent of the panel was picked (here, from the history or as the one used last), not only followed from the
    /// settings: while it can be used, an idle panel stays with it (see `alignIdleAgent()`).
    @ObservationIgnored var agentPicked = false
    /// The person started the agent (the start button of the empty panel, "+"): the panel names it from then on
    /// (see `isAgentRunning`, #902).
    var agentStarted = false

    @ObservationIgnored let historyConfig: AgentHistoryConfiguration?
    /// The files of the history; `nil` without a history or when its folder cannot be made.
    @ObservationIgnored var historyStore: AgentHistoryStore?
    /// The record of the open conversation: made with its first message, `nil` for a conversation opened for reading only.
    @ObservationIgnored var conversation: ConversationState? {
        didSet {
            shownIDs.update(open: conversation?.id)
            // A new conversation that was begun is the last one; one that was left (plus, deleted) leaves none.
            rememberLastUsed()
        }
    }
    /// The start of the panel switches agents and opens a conversation: what it keeps is written once it is done.
    @ObservationIgnored var isRestoringLastUsed = false
    /// A conversation of the history that is shown but not continued (the excluded folders changed since it was saved):
    /// the next message starts a new conversation.
    @ObservationIgnored var viewingOnly = false
    /// The record of the conversation that is shown only (it is watched like the open one: a note protected later closes it).
    @ObservationIgnored var viewed: ConversationState? { didSet { shownIDs.update(viewed: viewed?.id) } }
    /// The ids of the conversations that are open or shown, readable from the queue of the history (what is on the screen
    /// is never purged, whatever its date, even when it was opened after the purge was queued).
    @ObservationIgnored let shownIDs = ShownConversationIDs()
    /// Counts the reads of the list, and which one is on the screen: the result of an older one does not replace a newer one.
    @ObservationIgnored var historyRefreshes = 0
    @ObservationIgnored var historyShownRefresh = 0
    /// Everything the history does with its files runs here, one thing after another.
    /// It is shared with the other windows over the same folder (`AgentHistoryStore.queue(for:)`).
    @ObservationIgnored let historyQueue: DispatchQueue
    /// How many conversations were removed because they held a note that is protected now and could not be encrypted
    /// (the list of the history says so until the person has seen it).
    public internal(set) var historyRemovals = 0
    @ObservationIgnored var historySaveTask: Task<Void, Never>?
    /// What was protected when the history was last checked for conversations that hold the text of a protected note.
    @ObservationIgnored var lastReconciled: Set<String>?
    @ObservationIgnored var historyObservers: [() -> Void] = []
    /// Looks again for the temporary files that were too young to remove (see `cleanStrayTemporaryFiles`).
    @ObservationIgnored let strayCleanup = StrayTemporaryCleanup()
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
    /// The last message sent and who got it, for "Try Again" after a failure (see `AgentPanelModel+Retry`).
    var retryableTurn: RetryableTurn?
    /// Changes with every new conversation; a turn of an older one does not touch the entries any more.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var cancelRequested = false
    @ObservationIgnored var isShutDown = false
    @ObservationIgnored var nextID = 0
    /// Text that arrived and is not in `entries` yet: the answer is shown at most every `flushInterval`, not for
    /// every piece the stream delivers (each change redraws the transcript).
    @ObservationIgnored var pendingText = ""
    /// The agent started another message: the next text is an entry of its own, not a continuation of the last one.
    @ObservationIgnored var startsNewMessage = false
    @ObservationIgnored var flushTask: Task<Void, Never>?
    /// How many times streamed text was written to `entries` (tests check that the pieces are batched).
    @ObservationIgnored var textUpdates = 0
    /// What an ACP agent sent (text, tool calls, plans) and is not in `entries` yet, in the order it arrived. A long turn
    /// sends thousands of updates; they are applied together every `flushInterval`, so the transcript is drawn a few
    /// times a second instead of once per update.
    @ObservationIgnored var pendingUpdates: [PendingACPUpdate] = []
    /// How many batches of ACP updates were applied (tests check that thousands of updates make a few batches).
    @ObservationIgnored var updateBatches = 0
    /// Test hook: awaited before each event of an ACP agent is handled (lets a test hold the stream back).
    @ObservationIgnored var acpEventGate: (@MainActor (ACPEvent) async -> Void)?
    static let flushInterval: Duration = .milliseconds(60)
    /// What the user took off the chips (the note, or the text of the selection), until it changes.
    var dismissedNote: String?
    var dismissedNoteToken: ObjectIdentifier?
    var dismissedSelection: AgentContext.Selection?

    struct Built {
        let session: AgentSession
        let proposals: ProposalStore
        let excludedFolders: [String]
        let index: VaultIndex
        /// The notes the rules in the system prompt come from: their text is in the conversation (docs/16).
        let vaultRulePaths: [String]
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
    ///     builds the providers of the direct API.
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
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system,
        isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { _ in [] },
        vaultChanges: AsyncStream<[VaultChange]>? = nil,
        protectedPaths: @escaping @MainActor () -> Set<String> = { [] },
        history: AgentHistoryConfiguration? = nil
    ) {
        protectedPathsSource = protectedPaths
        historyConfig = history
        historyStore = history.map { AgentHistoryStore(directory: $0.directory) }
        historyQueue = AgentHistoryStore.queue(for: history?.directory, registering: shownIDs)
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
        // There is no default agent (#1038): the agent is chosen right after (`alignIdleAgent`, `restoreLastUsed`).
        backend = .api
        watchSettings()
        alignIdleAgent()
        syncExcludedFoldersFile()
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
                protectedCache = nil
                applySettings()
                watchSettings()
            }
        }
    }

    /// Cancels the running turn (the model is dropped with its window).
    public func shutdown() {
        // What streamed in but is still waiting for the next flush belongs to the conversation that is saved.
        flushText()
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

    public var canSend: Bool {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isRunning && !recipientGone && availability == .ready && hasText && pendingImageIntake == 0
    }

    // MARK: Sending

    /// Sends the draft with the context. Does nothing while a turn runs, without a key or an index, or with an
    /// empty draft.
    public func send() {
        guard canSend else { return }
        // An agent known not to take images: the message stays as it is, the person is told (nothing is dropped).
        if !imageAttachments.isEmpty, imageSupport == .refused {
            imageNotice = AgentImageRejection.unsupportedByAgent.message
            return
        }
        // A file the agent that is chosen now cannot take: the message stays as it is, the person is told.
        if let problem = firstRefusedFile {
            imageNotice = AgentAttachmentText.message(problem)
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        applySettings()
        leaveConversationThatCannotGoOn()
        refreshContext()
        let unsaved = hasUnsavedEdits()
        guard willSend(nil) else {
            append(.notice(.noteNotSaved))
            return
        }
        if unsaved { noteVaultChange() }
        _ = beginTurn(text, attached: attachedContext, retrying: nil)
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
    /// The MCP configuration of the app may have changed (the server was turned on or off, its address changed): when the
    /// servers a new session would get differ from what the running one got, the panel marks it out of date. Nothing is
    /// ended or restarted (#872).
    public func mcpConfigurationChanged() {
        // A remote agent never gets the local servers (docs/08): there is nothing a new conversation would change.
        if case .remote = backend { return }
        guard let started = sessionMCP, hasNoteTools != nil else { return }
        mcpConfigurationStale = acpMCPServers(started.capabilities) != started.servers
    }

    public func newConversation() {
        resetConversation(notice: nil)
    }

    /// Makes the settings take effect: a changed list of excluded folders starts a new conversation, because the
    /// old one may hold text from folders that are excluded now. The model and the key apply to the next request.
    public func applySettings() {
        // Whatever ends below, an idle panel moves to the only agent when its own cannot be used (#902).
        defer { alignIdleAgent() }
        protectedCache = nil
        syncExcludedFoldersFile()
        shownIDs.retentionDays = effective.historyRetentionDays
        reconcileHistory()
        adoptSealingByAnotherWindow()
        closeLockedConversationIfLocked()
        if !providerChosenHere, provider != effective.provider, backend == .api {
            // The default changed in the settings and nobody chose here: the panel follows it.
            resetConversation(notice: nil)
            provider = effective.provider
            backend = .api
            agentStarted = false
        }
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
        if isMissingAgent(backend), !recipientGone {
            // The agent was removed: its conversation is gone with it, and with it the agent that ran.
            backend = .api
            agentStarted = false
            agentPicked = false
            resetConversation(notice: nil)
            return
        }
        if let run = acp.run, run.excludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
            return
        }
        if endRemoteRunIfTargetChanged() { return }
        if quickProposals != nil, quickExcludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
            return
        }
        if endStaleTranscript() { return }
        guard let built else { return }
        if built.excludedFolders != effective.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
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
        quota = nil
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
        viewed = nil
        viewingOnly = false
        recipientGone = false
        handoff = []
        transcriptExcluded = nil
        transcriptProtected = nil
        dismissedNote = nil
        dismissedNoteToken = nil
        dismissedSelection = nil
        entries = []
        stepCache = StepCache()
        usage = TokenUsage()
        if let notice { append(.notice(notice)) }
    }

    func run(_ text: String, context: AgentContext, session: AgentSession, generation turn: Int) async {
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
            noteTurnFailure()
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
        if failure == .missingAPIKey { Task { await settings.refreshKey(for: provider.kind) } }
        append(.failure(failure))
    }

    func handle(_ event: AgentEvent) {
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
        case .quota(let update):
            recordQuota(update)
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

    func discardPendingText() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = ""
        pendingUpdates = []
    }

    func append(_ kind: AgentChatEntry.Kind) {
        // A conversation shown for reading only never gains an entry (its text is not ours to carry into a new record):
        // whatever adds to the transcript (a quick action, a proposal, a notice) first leaves it.
        if viewingOnly { resetConversation(notice: nil) }
        if transcriptExcluded == nil { noteTranscriptStart(kind) }
        nextID += 1
        entries.append(AgentChatEntry(id: nextID, kind: kind))
        if case .user = kind { startRecord() }
        recordEvidence(ofNew: kind)
        scheduleHistorySave()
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

    /// What the provider chosen now takes (an image or a PDF goes only to one that says so).
    var acceptsBinaryAttachments: Bool { make(box.value, secrets)?.acceptsBinaryAttachments ?? false }

    func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        guard let provider = make(box.value, secrets) else {
            let error = AgentError.malformedResponse(String(localized: "The provider is not available."))
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        return provider.respond(to: request)
    }
}
