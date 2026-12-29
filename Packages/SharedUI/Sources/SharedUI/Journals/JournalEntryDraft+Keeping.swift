import Foundation
import LockKit
import VaultKit

// What is typed in New Entry is kept on the device until Done or Cancel (``JournalDraftStore``): a moment after a
// change, when the app leaves the foreground, and when its vault closes.

extension JournalEntryDraft {
    struct Keeping {
        /// The journal the entry is kept for; it stays when the entry goes to another one in the end.
        var journal = ""
        /// This sheet has the entry of the journal; not when another window writes one, or when one cannot be read now.
        var isOwner = false
        /// The entry was written for a protected journal: it is never kept readable, wherever that journal went.
        var isSealed = false
        /// Done, Cancel, or the vault closed.
        var isOver = false
        var isRestoring = false
        var next: Task<Void, Never>?
    }

    private static let delay = Duration.seconds(1)

    /// Opens what was left unfinished in this journal.
    func takeKept() {
        guard let session, let store = session.items.entryDraftStore else { return }
        keeping.isSealed = session.isInLockedFolder(journal)
        guard store.claim(journal, for: self) else { return }
        switch store.kept(of: journal, session: session.session(for: journal)) {
        case .nothing: keeping.isOwner = true
        case .unreadable: store.release(journal, by: self)
        case .locked:
            store.release(journal, by: self)
            notice = .keptEntryIsLocked
        case .entry(let entry, let photos, let isEncrypted):
            // The mark of the journal may have gone since then.
            if isEncrypted { keeping.isSealed = true }
            keeping.isOwner = true
            keeping.isRestoring = true
            restore(
                entry,
                picks: entry.picks.compactMap { pick in
                    if let text = pick.text { return Pick(id: pick.id, content: .text(text)) }
                    return photos[pick.id].map { Pick(id: pick.id, content: .photo($0)) }
                })
            keeping.isRestoring = false
            if picks.count < entry.picks.count { notice = .photoUnreadable }
        }
    }

    func contentDidChange() {
        guard !keeping.isRestoring, !keeping.isOver, keeping.isOwner else { return }
        // Erased: the sheet may go away at once, and the old text must not come back.
        guard isUnsaved else {
            keep()
            return
        }
        guard keeping.next == nil else { return }
        keeping.next = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            self?.keep()
        }
    }

    /// Whether something is typed that is not in the vault yet, also while it is being written there.
    var isUnsaved: Bool { hasContent || isWorking }

    /// Keeps the entry as it is now. `false`: it is only in the memory.
    @discardableResult
    func keep() -> Bool {
        keeping.next?.cancel()
        keeping.next = nil
        guard !keeping.isOver, keeping.isOwner, let session, let store = session.items.entryDraftStore else {
            return false
        }
        guard isUnsaved else {
            store.remove(keeping.journal)
            return true
        }
        // Without the keys of a protected journal nothing is written.
        guard var key = session.keyForNewNote(in: keeping.journal) else { return false }
        // The entry may go to another journal in the end; the stricter one of the two counts.
        guard let targetKey = session.keyForNewNote(in: journal) else { return false }
        key = key ?? targetKey
        if key != nil { keeping.isSealed = true }
        if keeping.isSealed, key == nil {
            key = session.keyForKeptEntries()
            guard key != nil else { return false }
        }
        var photos: [UUID: JournalPhoto] = [:]
        for pick in picks { photos[pick.id] = pick.content.photo }
        let entry = JournalDraftStore.Entry(
            date: date.description, text: text, place: place, placeSource: placeSource,
            picks: picks.map { .init(id: $0.id, text: $0.content.text, photo: $0.content.photo?.fileExtension) })
        return store.keep(entry, photos: photos, of: keeping.journal, key: key)
    }

    /// Done or Cancel: nothing of the entry stays outside the vault. An entry that `isSaved` goes also when the vault
    /// closed while it was being written, unless another sheet has taken it over meanwhile.
    func forgetKept(isSaved: Bool = false) {
        let mayForget = keeping.isOwner && (!keeping.isOver || isSaved)
        if mayForget, let store = session?.items.entryDraftStore, store.claim(keeping.journal, for: self) {
            store.remove(keeping.journal)
        }
        stopKeeping()
    }

    /// The sheet goes away; what is kept stays.
    func stopKeeping() {
        keeping.next?.cancel()
        keeping.next = nil
        keeping.isOver = true
        session?.items.entryDraftStore?.release(keeping.journal, by: self)
    }

    /// The journal was renamed in the app, and what is kept moved with it.
    fileprivate func followKept(_ map: (String) -> String) {
        let new = map(keeping.journal)
        guard new != keeping.journal, let store = session?.items.entryDraftStore else { return }
        store.release(keeping.journal, by: self)
        keeping.journal = new
        if keeping.isOwner { keeping.isOwner = store.claim(new, for: self) }
    }
}

extension VaultSession {
    /// Keeps the entries that are typed in New Entry on the device, below `applicationSupport`.
    func keepsEntryDrafts(in applicationSupport: URL?) {
        items.entryDraftStore = applicationSupport.map {
            JournalDraftStore(applicationSupport: $0, vaultID: vault.id)
        }
    }

    /// The sheets of New Entry that are open.
    var openEntryDrafts: [JournalEntryDraft] {
        items.entryDrafts.removeAll { $0.draft?.keeping.isOver ?? true }
        return items.entryDrafts.compactMap(\.draft)
    }

    func keepEntryDrafts() {
        for draft in openEntryDrafts { draft.keep() }
    }

    /// The vault closes under the sheets.
    func closeEntryDrafts() {
        for draft in openEntryDrafts {
            draft.keep()
            draft.stopKeeping()
        }
    }

    /// The journals with an entry that leaving would lose: it could not be kept on the device.
    var journalsWithUnkeptEntry: [String] {
        openEntryDrafts.filter { $0.isUnsaved && !$0.keep() }.map { VaultPath.name(of: $0.journal) }
    }

    /// A folder became protected, or the keys came: no unfinished entry of its journals stays readable.
    func sealKeptEntries() {
        items.entryDraftStore?.seal(where: isInLockedFolder, key: keyForKeptEntries)
    }

    func keyForKeptEntries() -> LockPublicKey? {
        guard let key = try? locks.publicKey(), key.suite.isSupportedHere else { return nil }
        return key
    }

    func followEntryDrafts(_ moves: [(from: String, to: String)]) {
        let map = { (path: String) in Self.moved(path, by: moves) }
        items.entryDraftStore?.follow(map)
        // The new place may lie in a protected folder.
        sealKeptEntries()
        for draft in openEntryDrafts {
            draft.followKept(map)
            let new = map(draft.journal)
            if new != draft.journal { draft.follow(to: new) }
        }
    }
}
