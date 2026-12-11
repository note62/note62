import AgentKit
import Foundation
import IndexKit
import Observation
import VaultKit

/// Why a turn failed, for the panel to word in the language of the app. The details come from `AgentError`, whose
/// messages never contain the API key.
public enum AgentFailure: Equatable, Sendable {
    case missingAPIKey
    case network(String)
    case api(status: Int, message: String)
    case contextTooLarge
    case toolRoundLimit(Int)
    /// The build is sandboxed (Mac App Store): local agents cannot be started (ADR 0004).
    case acpSandboxed
    /// The chosen ACP agent is not in the settings any more.
    case acpAgentMissing
    /// The agent could not be started (not found, not executable).
    case acpLaunch(String)
    /// The agent exited or the connection broke; the text is the end of its error output when it had one.
    case acpDisconnected(String)
    case other(String)

    init(_ error: any Error) {
        switch error as? AgentError {
        case .missingAPIKey?: self = .missingAPIKey
        case .network(let message)?: self = .network(message)
        case .api(let status, _, let message, _)?: self = .api(status: status, message: message)
        case .contextTooLarge?: self = .contextTooLarge
        case .toolRoundLimit(let rounds)?: self = .toolRoundLimit(rounds)
        case let known?: self = .other(known.description)
        case nil: self = .other((error as NSError).localizedDescription)
        }
    }
}

/// Something the panel tells the user that is not an answer.
public enum AgentNotice: Equatable, Sendable {
    /// The turn was cancelled; what had arrived stays on screen.
    case cancelled
    /// The answer stopped at the output limit.
    case outputLimit
    /// The model declined to answer.
    case refusal
    /// The excluded folders changed, so the conversation started again (its text could contain what is excluded now).
    case foldersChanged
    /// The open note could not be written, so the agent would read an older text than the editor shows; the
    /// message was not sent (the draft is still there).
    case noteNotSaved
    /// The agent stopped because it reached its limit of requests in one turn.
    case turnLimit
}

/// What goes wrong when a proposal is approved, apart from a conflict (that is the status of the proposal).
public enum ProposalProblem: Equatable, Sendable {
    /// The path is locked, ignored or excluded from the agent now.
    case notAllowed
    case writeFailed(String)
    /// The note is open in the editor with changes that could not be written (or with an unsettled conflict), so
    /// the proposal would be checked against an older text than the one on screen.
    case noteNotSaved
}

/// One line of the conversation as the panel shows it.
public struct AgentChatEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// What the user wrote, and the note the context came from (the chip).
        case user(text: String, note: String?, selectionCharacters: Int?)
        /// The streamed answer; it grows while the turn runs.
        case assistant(text: String)
        /// A tool the agent used (`read_note`, `search_notes`, ...).
        case tool(name: String, isFinished: Bool, isError: Bool)
        case proposal(EditProposal, problem: ProposalProblem?, isBusy: Bool)
        /// A note of the context was left out (locked, excluded, missing).
        case skipped(path: String)
        case failure(AgentFailure)
        case notice(AgentNotice)
        /// The plan of an ACP agent; the agent sends it whole every time, so it is replaced in place.
        case plan([AgentPlanItem])
        /// A tool call of an ACP agent (a card that changes status while the agent works).
        case toolCall(AgentToolCard)
        /// `session/request_permission`: the agent asks and offers choices.
        case permission(AgentPermissionCard)
        /// Notes that changed in the vault during the turn and not through ACP: the agent wrote them with its own
        /// tools (docs/08, "Riziko"). `rescan` says the watcher lost events, so there may be more.
        case externalChanges(paths: [String], rescan: Bool)
    }

    public let id: Int
    public var kind: Kind
}

/// What the composer attaches: the open note and what is selected in it.
public struct AgentComposerContext: Equatable, Sendable {
    public var note: String?
    public var selection: AgentContext.Selection?

    public init(note: String? = nil, selection: AgentContext.Selection? = nil) {
        self.note = note
        self.selection = selection
    }
}

/// What the panel can do right now.
public enum AgentAvailability: Equatable, Sendable {
    case ready
    /// An ACP agent is chosen in a sandboxed build, which cannot start it (ADR 0004).
    case acpSandboxed
    /// The chosen ACP agent was removed from the settings.
    case acpAgentMissing
    /// There is no usable API key: the panel asks for one in the settings.
    case needsAPIKey
    /// The search index of the vault is not ready (the tools need it).
    case needsIndex
}

/// The view model of the agent panel (docs/08, docs/09): the conversation with its streamed answers, the context
/// chips, the cancelling of a turn, the new conversation and the approval of proposals. The work is done by
/// `AgentSession` and `ProposalStore` of AgentKit, this class only keeps what the panel shows.
@MainActor
@Observable
public final class AgentPanelModel {
    /// Makes the provider for a model ID. It is asked for every request, so a model changed in the settings
    /// applies to the next message without ending the conversation.
    public typealias ProviderFactory = @Sendable (_ model: String, _ secrets: any SecretStore) -> any AgentProvider

    public internal(set) var entries: [AgentChatEntry] = []
    /// What is typed in the composer.
    public var draft = ""
    public internal(set) var isRunning = false
    /// The tokens of the conversation so far.
    public internal(set) var usage = TokenUsage()
    /// The open note and its selection as last read.
    public private(set) var context = AgentComposerContext()

    /// Which agent the conversation talks to: the direct API or an ACP agent of the settings.
    public internal(set) var backend: AgentBackend

    @ObservationIgnored let vault: Vault
    @ObservationIgnored private let indexProvider: @MainActor () -> VaultIndex?
    @ObservationIgnored private let contextSource: @MainActor () -> AgentComposerContext
    @ObservationIgnored private let willSend: @MainActor (_ path: String?) -> Bool
    @ObservationIgnored let settings: AgentSettingsModel
    @ObservationIgnored let acpLauncher: ACPAgentLauncher
    @ObservationIgnored let isSandboxed: Bool
    @ObservationIgnored let acpMCPServers: @MainActor () -> [ACPMCPServer]
    @ObservationIgnored var acp = ACPState()
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private let makeProvider: ProviderFactory
    @ObservationIgnored private let modelBox: ModelBox

    @ObservationIgnored private var built: Built?
    @ObservationIgnored var runTask: Task<Void, Never>?
    /// Changes with every new conversation; a turn of an older one does not touch the entries any more.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var cancelRequested = false
    @ObservationIgnored var isShutDown = false
    @ObservationIgnored private var nextID = 0
    /// Text that arrived and is not in `entries` yet: the answer is shown at most every `flushInterval`, not for
    /// every piece the stream delivers (each change redraws the transcript).
    @ObservationIgnored var pendingText = ""
    @ObservationIgnored var flushTask: Task<Void, Never>?
    /// How many times streamed text was written to `entries` (tests check that the pieces are batched).
    @ObservationIgnored private(set) var textUpdates = 0
    static let flushInterval: Duration = .milliseconds(60)
    /// What the user took off the chips (the note, or the text of the selection), until it changes.
    private var dismissedNote: String?
    private var dismissedSelection: AgentContext.Selection?

    private struct Built {
        let session: AgentSession
        let proposals: ProposalStore
        let excludedFolders: [String]
        let index: VaultIndex
    }

    /// - Parameters:
    ///   - indexProvider: the index of the vault (`nil` while it is not ready).
    ///   - context: the open note and its selection.
    ///   - willSend: runs before a message is sent (`path` is `nil`) and before a proposal for `path` is approved:
    ///     the open note is written and it returns whether the file is now what the editor shows (the agent and the
    ///     check of the proposal read the file). Nothing happens when it returns `false`.
    ///   - providerFactory: how the provider is made; the default is the Claude API with the key of the settings.
    ///   - acpLauncher: how an ACP agent is started; the default starts a process (a Mac outside the sandbox).
    ///   - isSandboxed: the build runs in the App Sandbox and cannot start agents (ADR 0004).
    ///   - mcpServers: the MCP servers handed to the agent in `session/new` (the MCP server of Note62, docs/08).
    ///   - vaultChanges: what the watcher of the vault reports; the changes the agent made with its own tools are
    ///     found in it while a turn runs.
    public init(
        vault: Vault, settings: AgentSettingsModel, indexProvider: @escaping @MainActor () -> VaultIndex?,
        context: @escaping @MainActor () -> AgentComposerContext = { AgentComposerContext() },
        willSend: @escaping @MainActor (_ path: String?) -> Bool = { _ in true },
        providerFactory: ProviderFactory? = nil,
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system,
        isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor () -> [ACPMCPServer] = { [] },
        vaultChanges: AsyncStream<[VaultChange]>? = nil
    ) {
        self.vault = vault
        self.settings = settings
        self.indexProvider = indexProvider
        contextSource = context
        self.willSend = willSend
        makeProvider =
            providerFactory ?? { model, secrets in
                ClaudeProvider(configuration: ClaudeConfiguration(model: model), secrets: secrets)
            }
        modelBox = ModelBox(settings.settings.model)
        self.acpLauncher = acpLauncher
        self.isSandboxed = isSandboxed
        acpMCPServers = mcpServers
        backend = AgentBackend.initial(settings.settings)
        watchSettings()
        if let vaultChanges { forwardVaultChanges(vaultChanges) }
    }

    /// Applies a change of the settings whenever it happens, whether or not the panel is on screen: a turn that
    /// runs while the panel is hidden must not go on with the folders that are excluded now.
    private func watchSettings() {
        guard !isShutDown else { return }
        withObservationTracking {
            _ = settings.settings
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
        isShutDown = true
        generation += 1
        discardPendingText()
        runTask?.cancel()
        changesTask?.cancel()
        isRunning = false
        endACPConversation()
    }

    /// Passes the changes of the vault to the running ACP client.
    private func forwardVaultChanges(_ stream: AsyncStream<[VaultChange]>) {
        changesTask = Task { [weak self] in
            for await batch in stream {
                guard let self, !isShutDown else { return }
                await acp.run?.client.vaultDidChange(batch)
            }
        }
    }

    // MARK: State

    public var availability: AgentAvailability {
        if case .acp(let id) = backend {
            if settings.acpAgent(id) == nil { return .acpAgentMissing }
            return isSandboxed ? .acpSandboxed : .ready
        }
        switch settings.keyState {
        case .missing, .unavailable: return .needsAPIKey
        case .unknown, .stored: break
        }
        return indexProvider() == nil ? .needsIndex : .ready
    }

    public var canSend: Bool {
        !isRunning && availability == .ready && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The note and the selection the next message carries, as the chips show them: only what the agent may see
    /// (a locked or excluded note is not attached, so it has no chip) and what the user did not take off.
    public var attachedContext: AgentContext {
        let access = AgentNoteAccess(vault: vault, excludedFolders: settings.settings.excludedFolders)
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
        modelBox.value = settings.settings.model
        if case .acp(let id) = backend, settings.acpAgent(id) == nil {
            // The agent was removed: its conversation is gone with it, the panel is back at the API.
            backend = .api
            resetConversation(notice: nil)
            return
        }
        if let run = acp.run, run.excludedFolders != settings.settings.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
            return
        }
        guard let built else { return }
        if built.excludedFolders != settings.settings.excludedFolders {
            resetConversation(notice: entries.isEmpty ? nil : .foldersChanged)
        }
    }

    func resetConversation(notice: AgentNotice?) {
        generation += 1
        discardPendingText()
        endACPConversation()
        runTask?.cancel()
        runTask = nil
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
        dismissedNote = nil
        dismissedSelection = nil
        entries = []
        usage = TokenUsage()
        if let notice { append(.notice(notice)) }
    }

    /// The store the proposals of the running conversation live in (the API session's or the ACP client's).
    var activeProposals: ProposalStore? {
        if case .acp = backend { return acp.run?.proposals ?? acp.lastProposals }
        return built?.proposals
    }

    private func prepareSession() throws -> AgentSession {
        guard let index = indexProvider() else { throw AgentError.malformedResponse("The index is not ready.") }
        if let built, built.index === index, built.excludedFolders == settings.settings.excludedFolders {
            return built.session
        }
        let excluded = settings.settings.excludedFolders
        let proposals = ProposalStore(vault: vault, excludedFolders: excluded)
        let configuration = VaultToolsConfiguration(
            vault: vault, index: index, proposals: proposals, excludedFolders: excluded)
        let provider = LiveProvider(box: modelBox, secrets: settings.secrets, make: makeProvider)
        let session = AgentSession(
            provider: provider, tools: vaultTools(configuration), proposals: proposals, access: configuration.access)
        built = Built(session: session, proposals: proposals, excludedFolders: excluded, index: index)
        return session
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
            isRunning = false
            runTask = nil
        }
    }

    private func fail(_ error: any Error) {
        if (error as? AgentError) == .cancelled || error is CancellationError {
            append(.notice(.cancelled))
            return
        }
        let failure = AgentFailure(error)
        if failure == .missingAPIKey { Task { await settings.refreshKey() } }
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
        case .toolCallFinished(let name, let isError):
            if let index = entries.lastIndex(where: {
                if case .tool(let toolName, false, _) = $0.kind { toolName == name } else { false }
            }) {
                entries[index].kind = .tool(name: name, isFinished: true, isError: isError)
            }
        case .proposal(let proposal):
            append(.proposal(proposal, problem: nil, isBusy: false))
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
        nextID += 1
        entries.append(AgentChatEntry(id: nextID, kind: kind))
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
        guard let store = activeProposals, let index = proposalIndex(id),
            case .proposal(_, _, false) = entries[index].kind
        else { return }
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

/// The model ID the provider uses, readable from the provider's task.
private final class ModelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String

    init(_ value: String) { current = value }

    var value: String {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// A provider that makes the real one for every request, with the model that is chosen at that moment.
private struct LiveProvider: AgentProvider {
    let box: ModelBox
    let secrets: any SecretStore
    let make: AgentPanelModel.ProviderFactory

    var id: String { "anthropic" }

    func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        make(box.value, secrets).respond(to: request)
    }
}

extension AgentPanelModel {
    /// A model for a vault window: the open note and its selection come from the session.
    public convenience init(
        session: VaultSession, settings: AgentSettingsModel, providerFactory: ProviderFactory? = nil,
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system, isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor () -> [ACPMCPServer] = { [] }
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
            }, providerFactory: providerFactory, acpLauncher: acpLauncher, isSandboxed: isSandboxed,
            mcpServers: mcpServers, vaultChanges: session.changes())
    }
}
