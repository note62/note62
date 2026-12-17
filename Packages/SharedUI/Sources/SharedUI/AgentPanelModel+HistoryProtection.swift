import Foundation
import LockKit
import OSLog
import VaultKit

// Protected notes and the history (docs/16, "Konverzace agenta a zamčené poznámky"): a conversation that may hold the
// text of a note that is protected now is encrypted with the public key of the lock, whatever the way the note got
// protected. Fail closed: what cannot be told is treated as affected.

extension AgentPanelModel {
    private static let log = Logger(subsystem: "app.note62", category: "agent-history")

    /// What the lock asks of this window (`HistoryProtectionStep`).
    func protect(_ paths: [String], step: HistoryProtectionStep) -> Int {
        switch step {
        case .probe:
            return willProtect(paths, mayDelete: false, register: false)
        case .commit(let mayDelete):
            return willProtect(paths, mayDelete: mayDelete, register: true)
        case .retract:
            if let directory = historyStore?.directory {
                AgentHistoryStore.retractProtected(Self.registered(paths), for: directory)
            }
            return 0
        }
    }

    private static func registered(_ paths: [String]) -> Set<String> {
        Set(paths.map { ConversationEvidence.plain($0) + Vault.lockedSuffix })
    }

    /// Notes are about to be protected: what holds their text is encrypted first. With `mayDelete` `false` nothing is
    /// deleted; the conversations that cannot be encrypted are left as they are and counted in the result, so that the
    /// person can be asked (docs/16).
    @discardableResult
    func willProtect(_ paths: [String], mayDelete: Bool, register: Bool = true) -> Int {
        guard !paths.isEmpty else { return 0 }
        let added = Self.registered(paths)
        if register, let directory = historyStore?.directory { AgentHistoryStore.noteProtected(added, for: directory) }
        return sealAffected(protected: protectedPaths().union(added), mayDelete: mayDelete)
    }

    /// Looks at the history when what is protected has changed since it was last looked at (a note protected by a
    /// synchronization or by the command line has no hook before it is encrypted).
    func reconcileHistory() {
        guard let store = historyStore else { return }
        let protected = protectedPaths()
        transcriptProtected?.formIntersection(protected)
        guard lastReconciled != protected else { return }
        lastReconciled = protected
        cleanStrayTemporaryFiles(store)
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
    /// history. What cannot be encrypted is deleted when `mayDelete` (the note is protected already, or the person
    /// agreed), and the list says so (`historyRemovals`); otherwise it is left as it is. Returns how many conversations
    /// could not be encrypted and were not deleted. A file of a version this one does not know is never deleted, it is
    /// left as it is (and not counted).
    @discardableResult
    private func sealAffected(protected: Set<String>, mayDelete: Bool = true) -> Int {
        guard let store = historyStore, let config = historyConfig else { return 0 }
        var unsealable = 0
        let digests = ProtectionDigest.set(protected)
        let exists = Self.existence(in: vault)
        var changed = false
        if let state = conversation {
            state.started.formIntersection(digests)
            let evidence = currentEvidence(state)
            let isAffected = evidence.isAffected(protected: protected, started: state.started, exists: exists)
            if !state.isSealed && isAffected {
                let sealed = sealOpenConversation(
                    state, protected: protected, store: store, config: config, mayDelete: mayDelete)
                if sealed { changed = true } else { unsealable += 1 }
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
            unsealable += sealStored(affected, store: store, key: config.publicKey(), mayDelete: mayDelete)
            changed = true
        }
        closeViewedConversationIfGone(store: store)
        if changed { refreshHistoryLater() }
        return unsealable
    }

    /// Encrypts the conversations of the history that are affected; what cannot be encrypted is deleted when `mayDelete`.
    /// Returns how many could not be encrypted and were left.
    private func sealStored(
        _ affected: [(id: UUID, known: Bool)], store: AgentHistoryStore, key: LockPublicKey?, mayDelete: Bool
    ) -> Int {
        let outcome = historyQueue.sync { () -> SealOutcome in
            var outcome = SealOutcome()
            for entry in affected {
                if let key, (try? store.seal(entry.id, key: key)) != nil { continue }
                if !entry.known {
                    outcome.kept += 1
                } else if mayDelete {
                    store.delete(entry.id)
                    outcome.removed += 1
                } else {
                    outcome.left += 1
                }
            }
            return outcome
        }
        historyRemovals += outcome.removed
        if outcome.kept > 0 {
            Self.log.error("\(outcome.kept) saved conversation(s) of an unknown format could not be encrypted")
        }
        return outcome.left
    }

    private struct SealOutcome {
        var removed = 0
        var kept = 0
        var left = 0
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

    /// Returns `false` when the conversation cannot be encrypted and was left as it is (`mayDelete` is `false`).
    @discardableResult
    private func sealOpenConversation(
        _ state: ConversationState, protected: Set<String>, store: AgentHistoryStore, config: AgentHistoryConfiguration,
        endingTurn: Bool = true, mayDelete: Bool = true
    ) -> Bool {
        // Without the right to delete, the conversation is first written encrypted as it is, before anything about it
        // changes: when that fails, it stays exactly as it was (the turn goes on, the agent keeps its context).
        if !mayDelete, !writeEncryptedCopy(of: state, store: store, config: config) { return false }
        dropAgentContext(of: state, protected: protected, endingTurn: endingTurn)
        let key = config.publicKey()
        let snapshot = makeSnapshot(state)
        let written = historyQueue.sync { () -> Bool in
            guard let key, let snapshot else { return false }
            return (try? store.writeLocked(snapshot.record, key: key)) != nil
        }
        if written {
            state.isDirty = false
        } else if mayDelete {
            // It cannot be encrypted: no plain text of it stays on the disk.
            if historyQueue.sync(execute: { store.delete(state.id) }) { historyRemovals += 1 }
        }
        // Otherwise the encrypted copy is on the disk already and the next save writes the newest state.
        return true
    }

    private func writeEncryptedCopy(
        of state: ConversationState, store: AgentHistoryStore, config: AgentHistoryConfiguration
    ) -> Bool {
        // Nothing to write before the first message.
        guard let snapshot = makeSnapshot(state) else { return true }
        guard let key = config.publicKey() else { return false }
        return historyQueue.sync { (try? store.writeLocked(snapshot.record, key: key)) != nil }
    }

    /// The paths of the evidence follow the notes that were moved or renamed in the app. A locked note moves as
    /// `Note.md.n62lock`, the evidence names it `Note.md`; what was protected when a conversation began follows it too
    /// (also the locked notes of a moved folder), so that a moved locked note is not taken for a newly protected one.
    func followMoves(_ moves: [(from: String, to: String)]) {
        guard !moves.isEmpty else { return }
        let plainMoves = moves.map {
            (from: ConversationEvidence.plain($0.from), to: ConversationEvidence.plain($0.to))
        }
        // What is protected now, each with the path it had before the moves: every set that remembers protected
        // paths follows the moves through these pairs, so that they cannot differ.
        let pairs = protectedMovePairs(moves)
        let followed = { (started: Set<String>) -> Set<String> in
            var result = started
            for pair in pairs where started.contains(ProtectionDigest.of(pair.old)) {
                result.insert(ProtectionDigest.of(pair.new))
            }
            return result
        }
        // A moved protected note is the same protected note, not a newly protected one (`endStaleTranscript`).
        if let remembered = transcriptProtected {
            transcriptProtected = remembered.union(pairs.filter { remembered.contains($0.old) }.map(\.new))
        }
        guard let store = historyStore else { return }
        for state in [conversation, viewed].compactMap({ $0 }) {
            state.evidence.follow(moves)
            state.started = followed(state.started)
            state.isDirty = true
        }
        let openID = conversation?.id
        historyQueue.sync {
            for item in store.list() {
                guard case .plain(let id, let header?, _) = item, id != openID, var evidence = header.evidence else {
                    continue
                }
                let started = Set(header.started ?? [])
                let movedStarted = followed(started)
                guard
                    movedStarted != started
                        || evidence.paths.contains(where: { VaultSession.moved($0, by: plainMoves) != $0 })
                else { continue }
                evidence.follow(moves)
                var moved = header
                moved.evidence = evidence
                if movedStarted != started { moved.started = movedStarted.sorted() }
                try? store.writeHeader(moved)
            }
        }
    }

    /// The notes and folders protected now, with the path they had before `moves` (as `protectedPaths()` names them;
    /// a protected folder is `folder:Path`). The mark of a moved folder may still be at its old place: it follows the
    /// move after the observers.
    func protectedMovePairs(_ moves: [(from: String, to: String)]) -> [(old: String, new: String)] {
        var pairs: [(old: String, new: String)] = []
        for path in protectedPaths() {
            let isFolder = path.hasPrefix("folder:")
            let plain = isFolder ? String(path.dropFirst(7)) : path
            let label = { (item: String) in isFolder ? "folder:" + item : item }
            let moved = VaultSession.moved(plain, by: moves)
            if isFolder, moved != plain {
                pairs.append((old: path, new: label(moved)))
            } else if let move = moves.first(where: { VaultPath.isDescendant(plain, of: $0.to) }) {
                let rest = VaultPath.components(plain).dropFirst(VaultPath.components(move.to).count)
                pairs.append((old: label(([move.from] + rest).joined(separator: "/")), new: path))
            }
        }
        return pairs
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
