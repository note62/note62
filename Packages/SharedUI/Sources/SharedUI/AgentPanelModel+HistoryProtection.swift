import Foundation
import OSLog
import VaultKit

// Protected notes and the history (docs/16, "Konverzace agenta a zamčené poznámky"): a conversation that may hold the
// text of a note that is protected now is encrypted with the public key of the lock, whatever the way the note got
// protected. Fail closed: what cannot be told is treated as affected.

extension AgentPanelModel {
    private static let log = Logger(subsystem: "app.note62", category: "agent-history")

    /// Notes are about to be protected: what holds their text is encrypted first.
    func willProtect(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let added = Set(paths.map { ConversationEvidence.plain($0) + Vault.lockedSuffix })
        if let directory = historyStore?.directory { AgentHistoryStore.noteProtected(added, for: directory) }
        sealAffected(protected: protectedPaths().union(added))
    }

    /// Looks at the history when what is protected has changed since it was last looked at (a note protected by a
    /// synchronization or by the command line has no hook before it is encrypted).
    func reconcileHistory() {
        guard let store = historyStore else { return }
        let protected = protectedPaths()
        transcriptProtected?.formIntersection(protected)
        guard lastReconciled != protected else { return }
        lastReconciled = protected
        historyQueue.sync { store.removeStrayTemporaryFiles() }
        sealAffected(protected: protected)
    }

    /// A function that tells whether a note is a file now (it does not touch the model: it runs on the queue).
    static func existence(in vault: Vault) -> @Sendable (String) -> Bool {
        { path in
            guard let url = try? vault.url(for: path) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    /// Encrypts every conversation that may hold the text of a note of `protected`: the open one and the ones in the
    /// history. What cannot be encrypted is deleted, and the list says so (`historyRemovals`); a file of a version this
    /// one does not know is never deleted, it is left as it is.
    private func sealAffected(protected: Set<String>) {
        guard let store = historyStore, let config = historyConfig else { return }
        let digests = ProtectionDigest.set(protected)
        let exists = Self.existence(in: vault)
        var changed = false
        if let state = conversation {
            state.started.formIntersection(digests)
            let evidence = currentEvidence(state)
            let isAffected = evidence.isAffected(protected: protected, started: state.started, exists: exists)
            if !state.isSealed && isAffected {
                sealOpenConversation(state, protected: protected, store: store, config: config)
                changed = true
            }
        }
        viewed?.started.formIntersection(digests)
        let openID = conversation?.id
        // What is affected is found without the key; the shrinking of what was protected when a conversation began is
        // written on the way.
        let affected = historyQueue.sync { () -> [(id: UUID, known: Bool)] in
            var found: [(id: UUID, known: Bool)] = []
            for item in store.list() {
                guard case .plain(let id, let header, _) = item, id != openID else { continue }
                guard let header, let evidence = header.evidence else {
                    // A file that cannot be read may hold text too, but with nothing protected there is nothing to hold.
                    if !protected.isEmpty { found.append((id, false)) }
                    continue
                }
                let started = Set(header.started ?? []).intersection(digests)
                if started != Set(header.started ?? []) {
                    var shrunk = header
                    shrunk.started = started.sorted()
                    try? store.writeHeader(shrunk)
                }
                if evidence.isAffected(protected: protected, started: started, exists: exists) {
                    found.append((id, true))
                }
            }
            return found
        }
        if !affected.isEmpty {
            let key = config.publicKey()
            let outcome = historyQueue.sync { () -> (removed: Int, kept: Int) in
                var removed = 0
                var kept = 0
                for entry in affected {
                    if let key, (try? store.seal(entry.id, key: key)) != nil { continue }
                    if entry.known {
                        store.delete(entry.id)
                        removed += 1
                    } else {
                        kept += 1
                    }
                }
                return (removed, kept)
            }
            historyRemovals += outcome.removed
            if outcome.kept > 0 {
                Self.log.error("\(outcome.kept) saved conversation(s) of an unknown format could not be encrypted")
            }
            changed = true
        }
        closeViewedConversationIfGone(store: store)
        if changed { refreshHistoryLater() }
    }

    /// What is shown for reading only leaves the screen when its file was encrypted or removed: it may hold the text of a
    /// note that is protected now.
    private func closeViewedConversationIfGone(store: AgentHistoryStore) {
        guard let shown = viewed, !shown.isSealed else { return }
        let gone = historyQueue.sync { store.isLocked(shown.id) || !store.hasPlain(shown.id) }
        if gone { resetConversation(notice: nil) }
    }

    /// A conversation that is encrypted goes on without anything the agent holds of it.
    func dropAgentContext(of state: ConversationState, protected: Set<String>, endingTurn: Bool = true) {
        state.isSealed = true
        // The agent must not go on with what it holds of the protected notes: the sessions end, nothing is resumed or
        // handed over, and the next message starts a fresh context (as when an encrypted conversation is opened).
        state.acpSessionID = nil
        state.acpResume = nil
        handoff = []
        if endingTurn { stopConversation() }
        // What is being protected counts as known from here, so the sealed conversation is not ended once more for it.
        transcriptProtected = protected
        if !entries.isEmpty { append(.notice(.freshAgentContext)) }
    }

    /// Another window encrypted the open conversation (or protected a note it holds, which this window has not written to the
    /// disk yet): this window drops what its agent holds of it before it sends the next message (a stale history or a
    /// session to load would carry the text of the protected note on). `endingTurn` is `false` for a turn that is being
    /// started (the agent is launched): it goes on, with a fresh context.
    func adoptSealingByAnotherWindow(endingTurn: Bool = true) {
        guard let store = historyStore, let config = historyConfig, let state = conversation, !state.isSealed else {
            return
        }
        if store.isLocked(state.id) {
            dropAgentContext(of: state, protected: protectedPaths(), endingTurn: endingTurn)
            return
        }
        let registered = AgentHistoryStore.newlyProtected(for: store.directory)
        guard !registered.isEmpty,
            currentEvidence(state).isAffected(
                protected: registered, started: state.started, exists: Self.existence(in: vault))
        else { return }
        sealOpenConversation(
            state, protected: protectedPaths().union(registered), store: store, config: config, endingTurn: endingTurn)
    }

    private func sealOpenConversation(
        _ state: ConversationState, protected: Set<String>, store: AgentHistoryStore, config: AgentHistoryConfiguration,
        endingTurn: Bool = true
    ) {
        dropAgentContext(of: state, protected: protected, endingTurn: endingTurn)
        let key = config.publicKey()
        let snapshot = makeSnapshot(state)
        let written = historyQueue.sync { () -> Bool in
            guard let key, let snapshot else { return false }
            return (try? store.writeLocked(snapshot.record, key: key)) != nil
        }
        if written {
            state.isDirty = false
        } else {
            // It cannot be encrypted: no plain text of it stays on the disk.
            if historyQueue.sync(execute: { store.delete(state.id) }) { historyRemovals += 1 }
        }
    }

    /// The paths of the evidence follow the notes that were moved or renamed in the app.
    func followMoves(_ moves: [(from: String, to: String)]) {
        guard let store = historyStore, !moves.isEmpty else { return }
        for state in [conversation, viewed].compactMap({ $0 }) {
            state.evidence.follow(moves)
            state.isDirty = true
        }
        let openID = conversation?.id
        historyQueue.sync {
            for item in store.list() {
                guard case .plain(let id, let header?, _) = item, id != openID, var evidence = header.evidence,
                    evidence.paths.contains(where: { VaultSession.moved($0, by: moves) != $0 })
                else { continue }
                evidence.follow(moves)
                var moved = header
                moved.evidence = evidence
                try? store.writeHeader(moved)
            }
        }
    }

    /// An encrypted conversation that is open or shown leaves the screen and the memory when the notes lock.
    func closeLockedConversationIfLocked() {
        guard historyConfig?.unlockedSession() == nil else { return }
        guard [conversation, viewed].contains(where: { $0?.isSealed == true }) else { return }
        resetConversation(notice: nil)
        refreshHistoryLater()
    }

    /// The person has seen that conversations were removed because they could not be encrypted.
    public func acknowledgeHistoryRemovals() { historyRemovals = 0 }
}
