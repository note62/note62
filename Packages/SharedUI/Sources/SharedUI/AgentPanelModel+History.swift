import AgentKit
import Foundation
import LockKit
import OSLog
import VaultKit

// The history of the conversations of the panel (docs/08, "Historie konverzací"; docs/16 for the protected notes).
// The conversation is saved while it goes on; the plus button leaves it in the history and starts a new one. This file
// keeps the record of the conversation that is open, saves it, lists the history and opens another conversation. The
// protection of the notes is in `AgentPanelModel+HistoryProtection`. The files are `AgentHistoryStore`; every use of
// it runs on `historyQueue`, one after another, so that no write overtakes a sealing and the main thread does not wait
// for the disk (except where a sealing must be done before notes are encrypted).

extension AgentPanelModel {
    // MARK: Start and end

    /// The folder of the history of `vault` in Application Support (outside the vault, so it is neither synchronized nor
    /// part of a copy of the vault).
    public static func historyDirectory(for vault: Vault) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return AgentHistoryStore.directory(vault: vault.id, applicationSupport: support)
    }

    /// Prepares the folder, follows the protection and the moves of notes.
    func startHistory() {
        guard let config = historyConfig, let store = historyStore else { return }
        do { try store.prepare() } catch {
            // Without a folder nothing is saved, and the panel works as it did before.
            historyStore = nil
            return
        }
        cleanStrayTemporaryFiles(store)
        historyObservers = [
            config.observeProtection { [weak self] paths, step in self?.protect(paths, step: step) ?? 0 },
            config.observeMoves { [weak self] moves in self?.followMoves(moves) },
        ]
        reconcileHistory()
        Task { await refreshHistory() }
    }

    func stopHistory() {
        saveConversation()
        strayCleanup.stop()
        historyQueue.sync {}
        for remove in historyObservers { remove() }
        historyObservers = []
    }

    /// Removes the temporary files of interrupted writes. A file younger than the limit may belong to a write under way,
    /// so it is left, and the folder is looked at again once it is old enough: after a crash and a quick restart the
    /// readable copy would otherwise stay on the disk until the next change of what is protected.
    func cleanStrayTemporaryFiles(_ store: AgentHistoryStore) {
        let cleanup = strayCleanup
        let queue = historyQueue
        cleanup.start()
        queue.sync { cleanup.run(store, on: queue) }
    }

    /// Whether the history is on in this window.
    public var hasHistory: Bool { historyStore != nil }

    /// Whether an encrypted conversation can be opened now: the notes are unlocked.
    public var canOpenLockedConversations: Bool { historyConfig?.unlockedSession() != nil }

    /// Waits until what was handed to the disk is written (tests, and the end of the window).
    func flushHistory() { historyQueue.sync {} }

    // MARK: The record

    /// Starts the record of a conversation with its first message.
    func startRecord() {
        guard historyStore != nil, conversation == nil else { return }
        let now = historyConfig?.now() ?? Date()
        transcriptProtected?.formIntersection(protectedPaths())
        conversation = ConversationState(
            createdAt: now, started: ProtectionDigest.set(transcriptProtected ?? protectedPaths()))
    }

    /// The conversation as a file, `nil` before the first message.
    func makeSnapshot(_ state: ConversationState) -> ConversationSnapshot? {
        guard
            case .user(let first, _, _)? = entries.first(where: { if case .user = $0.kind { true } else { false } })?
                .kind
        else { return nil }
        let evidence = currentEvidence(state)
        // Once open ended, always (the cards that made it so are not restored).
        state.evidence.isOpenEnded = evidence.isOpenEnded
        // Only what is still protected can have been protected when it began (a note that was protected, unprotected
        // and protected again is protected anew).
        state.started.formIntersection(ProtectionDigest.set(protectedPaths()))
        let record = ConversationRecord(
            id: state.id, createdAt: state.createdAt, updatedAt: state.updatedAt,
            title: ConversationRecord.title(of: first), agent: storedAgent,
            excludedFolders: transcriptExcluded ?? effective.excludedFolders, acpSessionID: state.acpSessionID,
            entries: StoredEntry.stored(entries))
        return ConversationSnapshot(record: record, evidence: evidence, started: state.started)
    }

    var storedAgent: StoredAgent {
        // A conversation without its recipient is saved with the one it was held with, not with what the panel shows
        // (a rename of a note saves it too); only the person's choice (`handOver`) changes it.
        if recipientGone, let gone = goneRecipient { return gone }
        switch backend {
        case .api:
            return StoredAgent(backend: "api", provider: provider.rawValue, acpID: nil, name: currentAgentName)
        case .acp(let id):
            return StoredAgent(backend: "acp", provider: nil, acpID: id, name: currentAgentName)
        case .remote(let id):
            return StoredAgent(backend: "remote", provider: nil, acpID: id, name: currentAgentName)
        }
    }

    // MARK: Saving

    /// Saves the conversation a little later (the answer streams in, and every piece would write the file). It is
    /// called when the conversation changes, so it also dates the change.
    func scheduleHistorySave() {
        guard historyStore != nil, !isShutDown, let state = conversation else { return }
        state.updatedAt = historyConfig?.now() ?? Date()
        state.isDirty = true
        armHistorySave()
    }

    private func armHistorySave() {
        guard historySaveTask == nil else { return }
        historySaveTask = Task { [weak self] in
            // A write that keeps failing is tried less and less often (the record is encoded every time).
            let failures = self?.conversation?.failedWrites ?? 0
            try? await Task.sleep(for: Self.historySaveInterval * (1 << min(failures, 7)))
            guard !Task.isCancelled else { return }
            self?.historySaveTask = nil
            self?.saveConversation()
        }
    }

    /// A write that failed (a full disk): the conversation is changed again as far as the disk is concerned, so the next
    /// save (also the one of `saveHistoryNow()` and of the end of the window) writes it again.
    private func writeFailed(_ id: UUID) {
        // A write that was refused because the conversation was deleted is not tried again.
        if let directory = historyStore?.directory, AgentHistoryStore.wasDeleted(id, for: directory) { return }
        guard let state = conversation, state.id == id else {
            // The window moved to another conversation meanwhile: the last changes of the old one are not on the disk.
            Logger(subsystem: "app.note62", category: "agent-history").error(
                "The history of a conversation was not written.")
            return
        }
        state.isDirty = true
        state.failedWrites += 1
        if !isShutDown { armHistorySave() }
    }

    /// Before a message is added: a conversation opened for reading only is not continued, and one that another window
    /// deleted is left; the message starts a new conversation.
    func leaveConversationThatCannotGoOn() {
        endConversationDeletedElsewhere()
        if viewingOnly || recipientGone { resetConversation(notice: nil) }
    }

    /// The open conversation was deleted in another window: the panel starts a new one before the next message, so the
    /// message goes to a conversation of its own (and is saved). Until then what is on the screen stays, and a turn that
    /// is running goes on; it is only not saved.
    func endConversationDeletedElsewhere() {
        guard let directory = historyStore?.directory, let state = conversation,
            AgentHistoryStore.wasDeleted(state.id, for: directory)
        else { return }
        // What the person took off the chips is not undone by the new conversation (a note they did not want to send
        // stays unsent).
        let chips = (note: dismissedNote, token: dismissedNoteToken, selection: dismissedSelection)
        conversation = nil
        resetConversation(notice: .conversationDeleted)
        dismissedNote = chips.note
        dismissedNoteToken = chips.token
        dismissedSelection = chips.selection
        refreshHistoryLater()
    }

    /// Hands the conversation to the disk: plain, or encrypted when it holds the text of a protected note (then it is
    /// never written plain again, not even when another window encrypted it: the file on the disk is looked at first).
    /// A conversation that is only shown is not written, and one that did not change is not either.
    func saveConversation() {
        historySaveTask?.cancel()
        historySaveTask = nil
        guard let store = historyStore, let state = conversation, state.isDirty else { return }
        if AgentHistoryStore.wasDeleted(state.id, for: store.directory) {
            // Deleted in another window: nothing is written, and nothing on the screen is touched.
            state.isDirty = false
            return
        }
        reconcileHistory()
        adoptSealingByAnotherWindow()
        guard let snapshot = makeSnapshot(state) else { return }
        let id = snapshot.record.id
        let key = historyConfig?.publicKey()
        if state.isSealed {
            // Nothing is written when the key cannot be read: the plain text must not be.
            guard let key else { return }
            state.isDirty = false
            historyQueue.async { [weak self] in
                if (try? store.writeLocked(snapshot.record, key: key)) == nil {
                    Task { @MainActor in self?.writeFailed(id) }
                }
            }
            return
        }
        state.isDirty = false
        // A note that another window protects while this conversation holds newer evidence than the disk shows is found
        // here, when the file is written (on the queue the other window seals on). A conversation that the other window
        // encrypted meanwhile gets its newest changes written encrypted too.
        let directory = store.directory
        let exists = Self.existence(in: vault)
        let retrying = state.failedWrites > 0
        historyQueue.async { [weak self] in
            let protected = AgentHistoryStore.newlyProtected(for: directory)
            let affected =
                !protected.isEmpty
                && snapshot.evidence.isAffected(protected: protected, started: snapshot.started, exists: exists)
            var failed = false
            if store.isLocked(id) || affected {
                if let key {
                    failed = (try? store.writeLocked(snapshot.record, key: key)) == nil
                } else {
                    // It cannot be encrypted: nothing readable is written, and the save is tried again.
                    failed = true
                }
            } else {
                do {
                    try store.writePlain(snapshot.record, evidence: snapshot.evidence, started: snapshot.started)
                } catch {
                    failed = true
                }
            }
            if failed {
                Task { @MainActor in self?.writeFailed(id) }
            } else if retrying {
                Task { @MainActor in self?.conversation?.failedWrites = 0 }
            }
        }
    }

    /// Writes the conversation now (the end of a turn, the end of the window); tests call it to see the file.
    public func saveHistoryNow() {
        saveConversation()
        flushHistory()
    }

    // MARK: List

    /// Reads the folder (and removes what is too old): the conversations the list shows, the newest first. A damaged file
    /// is not in it. The folder is read on the queue of the history, not on the main thread.
    public func refreshHistory() async {
        guard let store = historyStore else {
            historyItems = []
            return
        }
        let days = effective.historyRetentionDays
        let now = historyConfig?.now() ?? Date()
        historyRefreshes += 1
        let refresh = historyRefreshes
        let shown = shownIDs
        let directory = store.directory
        // What is shown is read when the work runs, so a conversation opened after this was queued is not purged.
        shown.retentionDays = days
        let found = await onHistoryQueue { () -> (items: [AgentHistoryStore.Item], keeping: Set<UUID>) in
            // The time is the one of the settings now: a read that was queued before the person changed it does not purge
            // with the old one.
            let days = shown.retentionDays
            if days > 0 {
                store.purge(
                    before: now.addingTimeInterval(-Double(days) * 86_400),
                    keeping: AgentHistoryStore.shownIDs(for: directory))
            }
            return (store.list(), AgentHistoryStore.shownIDs(for: directory))
        }
        // A newer read was shown in the meantime: this result is older than what is on the screen.
        guard refresh > historyShownRefresh else { return }
        historyShownRefresh = refresh
        let keeping = found.keeping
        var items: [AgentHistoryItem] = []
        for item in found.items {
            switch item {
            case .plain(let id, let header?, _) where !keeping.contains(id):
                guard let title = header.title, let agent = header.agent else { continue }
                items.append(
                    AgentHistoryItem(
                        id: id, date: header.updatedAt, content: .conversation(title: title, agent: agent.name)))
            case .locked(let id, let modified) where !keeping.contains(id):
                items.append(AgentHistoryItem(id: id, date: modified, content: .locked))
            default:
                continue
            }
        }
        historyItems = items.sorted { $0.date > $1.date }
    }

    func refreshHistoryLater() { Task { await refreshHistory() } }

    // MARK: Queue

    /// Runs `work` on the queue of the history and returns when it is done, without blocking the main thread.
    func onHistoryQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let queue = historyQueue
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: Opening and deleting

    /// Opens a conversation of the history: the open one stays in it, this one is shown and goes on with the next message.
    /// The direct API gets its messages, an ACP agent loads its session when it can and otherwise gets the conversation as
    /// text with the first message. An encrypted conversation is the exception: the agent starts without it (docs/16).
    @discardableResult
    public func openConversation(_ id: UUID) -> AgentHistoryOpenResult {
        guard let store = historyStore, let config = historyConfig else { return .unavailable }
        if conversation?.id == id || viewed?.id == id { return .opened }
        // Anything that was protected since the file was written is encrypted before it is read.
        reconcileHistory()
        enum Loaded {
            case locked(Data)
            case plain(ConversationRecord, ConversationEvidence)
            case none
        }
        let loaded = historyQueue.sync { () -> Loaded in
            if let data = try? store.readLocked(id) { return .locked(data) }
            if let record = try? store.readPlain(id), let header = store.plainHeader(id) {
                return .plain(record, header.evidence ?? ConversationEvidence())
            }
            return .none
        }
        let record: ConversationRecord
        var evidence = ConversationEvidence()
        var sealed = false
        switch loaded {
        case .locked(let data):
            guard let session = config.unlockedSession() else { return .needsUnlock }
            guard let plain = try? session.decrypt(data),
                let opened = try? AgentHistoryStore.record(from: plain, id: id)
            else {
                refreshHistoryLater()
                return .unavailable
            }
            record = opened
            sealed = true
        case .plain(let opened, let held):
            record = opened
            evidence = held
        case .none:
            refreshHistoryLater()
            return .unavailable
        }
        resetConversation(notice: nil)
        restore(record, evidence: evidence, sealed: sealed)
        refreshHistoryLater()
        return .opened
    }

    /// The agent a stored conversation (or the agent used last) continues with. A conversation held with the Gemini
    /// CLI preset goes on with Antigravity when the settings converted that preset (`LegacyGeminiPreset`), so it does
    /// not silently continue with another provider; a hand-edited `gemini` record is still there and is used as it
    /// is. A copy of a known agent removed with the extra copies (`LegacyPresetCopies`, #1039) goes on with the copy
    /// that stayed.
    func restoredACPID(_ stored: String) -> String {
        guard acpAgent(stored) == nil else { return stored }
        if stored == LegacyGeminiPreset.oldID, acpAgent(LegacyGeminiPreset.newID) != nil {
            return LegacyGeminiPreset.newID
        }
        guard let presetID = LocalAgentRows.presetID(of: stored),
            let preset = ACPAgentCommand.presets.first(where: { $0.id == presetID }),
            let position = LocalAgentRows.knownAgentPosition(of: preset, in: effective.acpAgents)
        else { return stored }
        return effective.acpAgents[position].id
    }

    private func restoreRecipient(of record: ConversationRecord) {
        defer { goneRecipient = recipientGone ? record.agent : nil }
        // The conversation keeps the recipient it was held with, also when that one is gone from the settings: it is
        // shown, nothing is sent, and the earlier text goes to another agent only after the person chooses one.
        recipientGone = false
        switch record.agent.backend {
        case "acp":
            if let id = record.agent.acpID.map(restoredACPID) {
                backend = .acp(id)
                recipientGone = acpAgent(id) == nil
            } else {
                backend = .api
                recipientGone = true
            }
        case "remote":
            if let id = record.agent.acpID {
                backend = .remote(id)
                recipientGone = remoteAgent(id) == nil
            } else {
                backend = .api
                recipientGone = true
            }
        default:
            backend = .api
            if let saved = record.agent.provider.flatMap({ ProviderChoice(rawValue: $0) }) {
                provider = saved
            } else {
                // A provider this version does not know: it is not guessed, the panel's own is not the recipient.
                recipientGone = true
            }
        }
    }

    private func restore(_ record: ConversationRecord, evidence: ConversationEvidence, sealed: Bool) {
        restoreRecipient(of: record)
        providerChosenHere = true
        agentPicked = true
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
        for stored in record.entries.compactMap(\.value) {
            let restored = AgentChatEntry.Kind.restored(stored)
            if let attachments = restored.attachments {
                if let last = entries.indices.last, case .user = entries[last].kind {
                    entries[last].attachments = attachments
                }
                continue
            }
            nextID += 1
            var entry = AgentChatEntry(id: nextID, kind: restored.kind)
            entry.step = restored.step
            entry.stepInput = restored.input
            entry.isInterrupted = restored.interrupted
            entries.append(entry)
        }
        if recipientGone { appendRestoredNotice(.recipientGone(record.agent.name)) }
        let state = ConversationState(
            id: record.id, createdAt: record.createdAt, updatedAt: record.updatedAt, evidence: evidence,
            started: ProtectionDigest.set(protectedPaths()), acpSessionID: record.acpSessionID, isSealed: sealed)
        guard record.excludedFolders == effective.excludedFolders else {
            // It may hold text from folders that are excluded now: it is shown, and the agent does not get it. What is
            // shown is watched like an open conversation: a note protected later closes it.
            viewingOnly = true
            viewed = state
            transcriptExcluded = nil
            transcriptProtected = nil
            appendRestoredNotice(.readOnlyHistory)
            return
        }
        conversation = state
        transcriptExcluded = record.excludedFolders
        transcriptProtected = protectedPaths()
        if sealed {
            // It may quote a note that is protected now, and the agent never gets the text of one: it starts anew, with
            // no session to load and nothing handed over. Only the person sees the earlier messages.
            state.acpSessionID = nil
            appendRestoredNotice(.freshAgentContext)
            handoff = []
            return
        }
        if !recipientGone {
            if case .acp(let id) = backend, record.agent.acpID == id { state.acpResume = record.acpSessionID }
            if case .remote(let id) = backend, record.agent.acpID == id { state.acpResume = record.acpSessionID }
        }
        // Nothing is handed over before the person chooses who gets it.
        if recipientGone {
            handoff = []
        } else {
            handoff = Self.handoffTurns(of: entries, limit: Self.handoffLimit(backend: backend, provider: provider))
        }
    }

    private func appendRestoredNotice(_ notice: AgentNotice) {
        nextID += 1
        isRestoringHistory = true
        defer { isRestoringHistory = false }
        entries.append(AgentChatEntry(id: nextID, kind: .notice(notice)))
    }

    /// Whether there is something to delete: a conversation in the list, or the one that is open or shown (it is
    /// saved, and `deleteAllConversations()` removes it even when the list is empty).
    public var canDeleteHistory: Bool {
        historyStore != nil && (!historyItems.isEmpty || conversation != nil || viewed != nil)
    }

    /// Deletes one conversation of the history (the open one too: the panel starts a new one).
    public func deleteConversation(_ id: UUID) {
        guard let store = historyStore else { return }
        if conversation?.id == id || viewed?.id == id {
            conversation = nil
            resetConversation(notice: nil)
        }
        historyQueue.sync {
            // Noted on the queue of the folder, so no write of another window runs between the note and the removal.
            AgentHistoryStore.noteDeleted([id], for: store.directory)
            store.delete(id)
        }
        historyItems.removeAll { $0.id == id }
        refreshHistoryLater()
    }

    /// Deletes the whole history, and the conversation that is open.
    public func deleteAllConversations() {
        guard let store = historyStore else { return }
        conversation = nil
        if !entries.isEmpty || isRunning { resetConversation(notice: nil) }
        let directory = store.directory
        historyQueue.sync {
            // What is on the disk and what any window shows (it may not be on the disk yet) must not be written again.
            let found = store.list().map { item -> UUID in
                switch item {
                case .plain(let id, _, _), .locked(let id, _): id
                }
            }
            AgentHistoryStore.noteDeleted(Set(found).union(AgentHistoryStore.shownIDs(for: directory)), for: directory)
            store.deleteAll()
        }
        historyItems = []
        refreshHistoryLater()
    }
}

/// A conversation as it is handed to the disk: the file, and what the header says about it.
struct ConversationSnapshot: Sendable {
    let record: ConversationRecord
    let evidence: ConversationEvidence
    let started: Set<String>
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
                agent: agent, excludedFolders: [], acpSessionID: nil,
                entries: [
                    Lossy(.user(text: question, note: nil, selectionCharacters: nil)), Lossy(.assistant(text: answer)),
                ])
            if ago == 3 * 86_400, let key = historyConfig?.publicKey() {
                try? store.writeLocked(record, key: key)
            } else {
                try? store.writePlain(record, evidence: ConversationEvidence(), started: [])
            }
        }
        Task { await refreshHistory() }
    }
}
#endif
