import AgentKit
import Foundation
import LockKit
import VaultKit

// The history of the conversations of the panel (docs/08, "Historie konverzací"; docs/16 for the protected notes).
// The conversation is saved while it goes on; the plus button leaves it in the history and starts a new one. This file
// keeps the record of the conversation that is open, opens another one, and makes sure that a conversation that holds
// the text of a note protected later is encrypted. The files are `AgentHistoryStore`.

extension AgentPanelModel {
    // MARK: Start and end

    /// Prepares the folder, follows the protection and the moves of notes, removes what is too old.
    /// The folder of the history of `vault` in Application Support (outside the vault, so it is neither synchronized nor
    /// part of a copy of the vault).
    public static func historyDirectory(for vault: Vault) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return AgentHistoryStore.directory(vault: vault.id, applicationSupport: support)
    }

    func startHistory() {
        guard let config = historyConfig, let store = historyStore else { return }
        do { try store.prepare() } catch {
            // Without a folder nothing is saved, and the panel works as it did before.
            historyStore = nil
            return
        }
        historyObservers = [
            config.observeProtection { [weak self] paths in self?.willProtect(paths) },
            config.observeMoves { [weak self] moves in self?.followMoves(moves) },
        ]
        reconcileHistory()
        refreshHistory()
    }

    func stopHistory() {
        saveConversation()
        for remove in historyObservers { remove() }
        historyObservers = []
    }

    /// Whether the history is on in this window.
    public var hasHistory: Bool { historyStore != nil }

    /// Whether an encrypted conversation can be opened now: the notes are unlocked.
    public var canOpenLockedConversations: Bool { historyConfig?.unlockedSession() != nil }

    // MARK: The record

    /// Starts the record of a conversation with its first message.
    func startRecord() {
        guard historyStore != nil, conversation == nil else { return }
        conversation = ConversationState(
            createdAt: historyConfig?.now() ?? Date(), protectedAtStart: transcriptProtected ?? protectedPaths())
    }

    /// The notes the person attached to a message: their text goes to the agent.
    func recordContext(_ attached: AgentContext) {
        guard conversation != nil else { return }
        if let note = attached.currentNote { conversation?.evidence.add(note) }
        if let selection = attached.selection { conversation?.evidence.add(selection.path) }
        conversation?.evidence.add(contentsOf: attached.attachedNotes)
        scheduleHistorySave()
    }

    /// A change the agent suggested holds the text of the note (a new note only once it is applied: it did not exist before).
    func recordProposal(_ proposal: EditProposal) {
        guard proposal.kind == .edit || proposal.status == .applied else { return }
        recordEvidence([proposal.path])
    }

    func recordEvidence(_ paths: [String]) {
        guard conversation != nil, !paths.isEmpty else { return }
        conversation?.evidence.add(contentsOf: paths)
        scheduleHistorySave()
    }

    /// What a call of an ACP agent put into the conversation: the notes it names, and whether it may have read others.
    /// A call the agent may not make (a protected note) read nothing.
    func evidence(of card: AgentToolCard, input: JSONValue?, step: AgentStep) -> (named: [String], unknown: Bool) {
        if step.isProtected { return ([], false) }
        var named = card.locations.compactMap { Self.relativePath($0, root: vault.rootURL) }
        // The path the agent named in the arguments, when the update has no locations.
        var givenPaths = card.locations
        for key in ["path", "file_path", "filePath", "notebook_path"] {
            guard let value = input?[key]?.stringValue, !value.isEmpty else { continue }
            givenPaths.append(value)
            if card.locations.isEmpty {
                named.append(value.hasPrefix("/") ? Self.relativePath(value, root: vault.rootURL) ?? "" : value)
            }
        }
        named.removeAll { $0.isEmpty }
        if let tool = AgentStepDescriber.note62Tool([card.name, card.title]) {
            switch tool {
            case "read_note", "propose_edit", "get_backlinks":
                return (named, named.isEmpty)
            case "list_notes", "list_tags":
                // Names only.
                return (named, false)
            case "create_note":
                // A note that does not exist yet: it is recorded when the proposal is applied.
                return ([], false)
            default:
                return (named, true)
            }
        }
        switch card.kind {
        case .fetch, .think: return ([], false)
        case .delete, .move: return (named, false)
        case .search, .execute: return (named, true)
        case .read, .edit, .other: return (named, givenPaths.isEmpty)
        }
    }

    /// The evidence of the open conversation as it is now: the notes, and open ended when a call of the agent may have read
    /// notes it does not name.
    func currentEvidence(_ state: ConversationState) -> ConversationEvidence {
        var evidence = state.evidence
        let unknown = entries.contains {
            if case .toolCall(let card) = $0.kind { card.evidenceUnknown && card.status != .pending } else { false }
        }
        if unknown { evidence.isOpenEnded = true }
        return evidence
    }

    /// The conversation as a file, `nil` before the first message.
    func makeRecord(_ state: ConversationState) -> ConversationRecord? {
        guard
            case .user(let first, _, _)? = entries.first(where: { if case .user = $0.kind { true } else { false } })?
                .kind
        else { return nil }
        let evidence = currentEvidence(state)
        // Once open ended, always (the cards that made it so are not restored).
        state.evidence.isOpenEnded = evidence.isOpenEnded
        return ConversationRecord(
            id: state.id, createdAt: state.createdAt, updatedAt: historyConfig?.now() ?? Date(),
            title: ConversationRecord.title(of: first), agent: storedAgent, evidence: evidence,
            excludedFolders: transcriptExcluded ?? effective.excludedFolders,
            protectedAtStart: state.protectedAtStart.sorted(), acpSessionID: state.acpSessionID,
            entries: entries.map { Lossy(StoredEntry($0)) }.filter { $0.value != nil })
    }

    private var storedAgent: StoredAgent {
        switch backend {
        case .api:
            StoredAgent(backend: "api", provider: provider.rawValue, acpID: nil, name: currentAgentName)
        case .onDevice:
            StoredAgent(backend: "device", provider: nil, acpID: nil, name: currentAgentName)
        case .acp(let id):
            StoredAgent(backend: "acp", provider: nil, acpID: id, name: currentAgentName)
        }
    }

    // MARK: Saving

    /// Saves the conversation a little later (the answer streams in, and every piece would write the file).
    func scheduleHistorySave() {
        guard historyStore != nil, conversation != nil, historySaveTask == nil else { return }
        historySaveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.historySaveInterval)
            guard !Task.isCancelled else { return }
            self?.historySaveTask = nil
            self?.saveConversation()
        }
    }

    /// Writes the conversation now: plain, or encrypted when it holds the text of a protected note (then it is never
    /// written plain again). A conversation opened for reading only is not written.
    func saveConversation() {
        historySaveTask?.cancel()
        historySaveTask = nil
        guard let store = historyStore, let state = conversation, let record = makeRecord(state) else { return }
        do {
            if state.isSealed {
                // Nothing is written when the key cannot be read: the plain text must not be.
                guard let key = historyConfig?.publicKey() else { return }
                try store.writeLocked(record, key: key)
            } else {
                try store.writePlain(record)
            }
        } catch {
            // The next change tries again.
        }
    }

    /// Writes the conversation now (the end of a turn, the end of the window); tests call it to see the file.
    public func saveHistoryNow() { saveConversation() }

    // MARK: List

    /// Reads the folder: the conversations the list shows, the newest first. A damaged file is not in it.
    public func refreshHistory() {
        guard let store = historyStore else {
            historyItems = []
            return
        }
        purgeExpiredHistory()
        var items: [AgentHistoryItem] = []
        for item in store.list() {
            switch item {
            case .plain(let id, let header?, _) where id != conversation?.id:
                items.append(
                    AgentHistoryItem(
                        id: id, date: header.updatedAt,
                        content: .conversation(title: header.title, agent: header.agent.name)))
            case .locked(let id, let modified) where id != conversation?.id:
                items.append(AgentHistoryItem(id: id, date: modified, content: .locked))
            default:
                continue
            }
        }
        historyItems = items.sorted { $0.date > $1.date }
    }

    /// Removes the conversations older than the time of the settings (never the one that is open).
    func purgeExpiredHistory() {
        let days = effective.historyRetentionDays
        guard let store = historyStore, days > 0 else { return }
        let cutoff = (historyConfig?.now() ?? Date()).addingTimeInterval(-Double(days) * 86_400)
        store.purge(before: cutoff, keeping: conversation.map { [$0.id] } ?? [])
    }

    // MARK: Opening and deleting

    /// Opens a conversation of the history: the open one stays in it, this one is shown and goes on with the next message.
    /// The direct API gets its messages, an ACP agent loads its session when it can and otherwise gets the conversation as
    /// text with the first message.
    @discardableResult
    public func openConversation(_ id: UUID) -> AgentHistoryOpenResult {
        guard let store = historyStore, let config = historyConfig else { return .unavailable }
        if conversation?.id == id { return .opened }
        // Anything that was protected since the file was written is encrypted before it is read.
        reconcileHistory()
        let record: ConversationRecord
        var sealed = false
        if let data = try? store.readLocked(id) {
            guard let session = config.unlockedSession() else { return .needsUnlock }
            guard let plain = try? session.decrypt(data),
                let opened = try? AgentHistoryStore.record(from: plain, id: id)
            else {
                refreshHistory()
                return .unavailable
            }
            record = opened
            sealed = true
        } else if let opened = try? store.readPlain(id) {
            record = opened
        } else {
            refreshHistory()
            return .unavailable
        }
        resetConversation(notice: nil)
        restore(record, sealed: sealed)
        refreshHistory()
        return .opened
    }

    private func restore(_ record: ConversationRecord, sealed: Bool) {
        switch record.agent.backend {
        case "acp":
            if let id = record.agent.acpID, acpAgent(id) != nil { backend = .acp(id) } else { backend = .api }
        case "device":
            backend = .onDevice
            provider = .appleOnDevice
        default:
            backend = .api
            let saved = record.agent.provider.flatMap { ProviderChoice(rawValue: $0) } ?? provider
            provider = saved == .appleOnDevice ? .anthropic : saved
        }
        if backend == .api, provider == .appleOnDevice { provider = .anthropic }
        providerChosenHere = true
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
        for stored in record.entries.compactMap(\.value) {
            let restored = AgentChatEntry.Kind.restored(stored)
            nextID += 1
            var entry = AgentChatEntry(id: nextID, kind: restored.kind)
            entry.step = restored.step
            entry.stepInput = restored.input
            entry.isInterrupted = restored.interrupted
            entries.append(entry)
        }
        guard record.excludedFolders == effective.excludedFolders else {
            // It may hold text from folders that are excluded now: it is shown, and the agent does not get it.
            viewingOnly = true
            transcriptExcluded = nil
            transcriptProtected = nil
            appendRestoredNotice(.readOnlyHistory)
            return
        }
        let state = ConversationState(
            id: record.id, createdAt: record.createdAt, evidence: record.evidence,
            protectedAtStart: protectedPaths(), acpSessionID: record.acpSessionID, isSealed: sealed)
        if case .acp(let id) = backend, record.agent.acpID == id { state.acpResume = record.acpSessionID }
        conversation = state
        transcriptExcluded = record.excludedFolders
        transcriptProtected = state.protectedAtStart
        handoff = Self.handoffTurns(
            of: entries, limit: Self.handoffLimit(backend: backend, provider: provider))
    }

    private func appendRestoredNotice(_ notice: AgentNotice) {
        nextID += 1
        entries.append(AgentChatEntry(id: nextID, kind: .notice(notice)))
    }

    /// Deletes one conversation of the history (the open one too: the panel starts a new one).
    public func deleteConversation(_ id: UUID) {
        guard let store = historyStore else { return }
        if conversation?.id == id {
            conversation = nil
            resetConversation(notice: nil)
        }
        store.delete(id)
        refreshHistory()
    }

    /// Deletes the whole history, and the conversation that is open.
    public func deleteAllConversations() {
        guard let store = historyStore else { return }
        conversation = nil
        if !entries.isEmpty || isRunning { resetConversation(notice: nil) }
        store.deleteAll()
        refreshHistory()
    }

    // MARK: Protected notes (docs/16)

    /// Notes are about to be protected: what holds their text is encrypted first.
    private func willProtect(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let added = Set(paths.map { ConversationEvidence.plain($0) + Vault.lockedSuffix })
        sealAffected { _ in added }
    }

    /// Encrypts the conversations that may hold the text of a note that was protected since they began (`protectedPaths` is
    /// not the same as when it ran last): the open one and the ones in the history. Fail closed: what cannot be
    /// encrypted is deleted.
    func reconcileHistory() {
        guard historyStore != nil else { return }
        let protected = protectedPaths()
        guard lastReconciled != protected else { return }
        let before = lastReconciled
        lastReconciled = protected
        sealAffected { base in protected.subtracting(base ?? before ?? []) }
    }

    /// Encrypts every conversation that may hold the text of a note in `newlyProtected`, which says for the notes protected
    /// when a conversation began (`nil` for a file that cannot be read) which ones are new to it.
    private func sealAffected(_ newlyProtected: (_ began: Set<String>?) -> Set<String>) {
        guard let store = historyStore, let config = historyConfig else { return }
        var changed = false
        if let state = conversation, !state.isSealed,
            currentEvidence(state).isAffected(by: newlyProtected(state.protectedAtStart), exists: noteExists)
        {
            sealOpenConversation(state, store: store, config: config)
            changed = true
        }
        for item in store.list() {
            guard case .plain(let id, let header, _) = item, id != conversation?.id else { continue }
            let newly = newlyProtected(header.map { Set($0.protectedAtStart) })
            guard !newly.isEmpty else { continue }
            // A file that cannot be read may hold text too: it counts as affected.
            guard header?.evidence.isAffected(by: newly, exists: noteExists) ?? true else { continue }
            if let key = config.publicKey(), (try? store.seal(id, key: key)) != nil {
                changed = true
            } else {
                store.delete(id)
                changed = true
            }
        }
        if changed { refreshHistory() }
    }

    private func sealOpenConversation(
        _ state: ConversationState, store: AgentHistoryStore, config: AgentHistoryConfiguration
    ) {
        state.isSealed = true
        guard let record = makeRecord(state), let key = config.publicKey(),
            (try? store.writeLocked(record, key: key)) != nil
        else {
            // It cannot be encrypted: no plain text of it stays on the disk.
            store.delete(state.id)
            return
        }
    }

    private func noteExists(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// The paths of the evidence follow the notes that were moved or renamed in the app.
    private func followMoves(_ moves: [(from: String, to: String)]) {
        guard let store = historyStore, !moves.isEmpty else { return }
        conversation?.evidence.follow(moves)
        for item in store.list() {
            guard case .plain(let id, let header?, _) = item, id != conversation?.id,
                header.evidence.paths.contains(where: { VaultSession.moved($0, by: moves) != $0 })
            else { continue }
            guard var record = try? store.readPlain(id) else { continue }
            record.evidence.follow(moves)
            try? store.writePlain(record)
        }
    }

    /// An encrypted conversation that is open leaves the screen and the memory when the notes lock.
    func closeLockedConversationIfLocked() {
        guard let state = conversation, state.isSealed, historyConfig?.unlockedSession() == nil else { return }
        resetConversation(notice: nil)
        refreshHistory()
    }
}

#if DEBUG
extension AgentPanelModel {
    /// Debug builds, for the screenshots (`-N62AgentDemoHistory YES`): a few made-up conversations in the history
    /// folder, one of them encrypted with the key of the vault when it has one.
    public func seedDemoHistory(czech: Bool) {
        guard let store = historyStore, store.list().isEmpty else { return }
        let now = historyConfig?.now() ?? Date()
        let agent = StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude")
        struct Sample {
            let question: String
            let answer: String
            let ago: Double
        }
        let samples: [Sample] = [
            Sample(
                question: czech ? "Co mám dnes udělat v zahradě?" : "What should I do in the garden today?",
                answer: czech ? "Dnes zbývají dva otevřené úkoly." : "Two tasks are still open today.", ago: 3_600),
            Sample(
                question: czech ? "Shrň poznámku o projektu" : "Summarize the project note",
                answer: czech ? "Poznámka popisuje tři kroky." : "The note describes three steps.", ago: 3 * 86_400),
            Sample(
                question: czech ? "Najdi úkoly po termínu" : "Find overdue tasks",
                answer: czech ? "Po termínu je jeden úkol." : "One task is overdue.", ago: 20 * 86_400),
        ]
        for sample in samples {
            let (question, answer, ago) = (sample.question, sample.answer, sample.ago)
            let date = now.addingTimeInterval(-ago)
            let record = ConversationRecord(
                id: UUID(), createdAt: date, updatedAt: date, title: ConversationRecord.title(of: question),
                agent: agent, evidence: ConversationEvidence(), excludedFolders: [], protectedAtStart: [],
                acpSessionID: nil,
                entries: [
                    Lossy(.user(text: question, note: nil, selectionCharacters: nil)), Lossy(.assistant(text: answer)),
                ])
            try? store.writePlain(record)
            if ago == 3 * 86_400, let key = historyConfig?.publicKey() {
                try? store.writeLocked(record, key: key)
            }
        }
        refreshHistory()
    }
}
#endif
