import Foundation
import Observation
import VaultKit

/// The favorites of one vault, shared by all its windows (they run in one process): one list, one queue of
/// changes that the file has not taken yet, one message and one loop that writes. ``VaultSession`` only reads it
/// and calls it. The list shown is what the file had when it was last read or written (`base`) with the waiting
/// changes (`pending`) applied in the order they were made, so a rename that comes after a removal is applied
/// after it, in the window that made either and in the file.
@MainActor
@Observable
final class FavoritesHub {
    private struct Entry {
        weak var hub: FavoritesHub?
    }

    private static var registry: [String: Entry] = [:]

    /// The hub of the vault, made when the first window asks for it; it lives as long as a window holds it.
    static func shared(for vault: Vault) -> FavoritesHub {
        let key = vault.rootURL.standardizedFileURL.path
        if let hub = registry[key]?.hub { return hub }
        registry = registry.filter { $0.value.hub != nil }
        let hub = FavoritesHub(store: FavoritesStore(vault: vault))
        registry[key] = Entry(hub: hub)
        return hub
    }

    private let store: FavoritesStore
    private(set) var list = FavoritesList()
    private(set) var problem: FavoritesProblem?
    /// What the file had when it was last read or written.
    private var base = FavoritesList()
    /// The changes that the file has not taken yet. The batch that is being written is the first of them.
    private var pending: [FavoritesChange] = []
    /// Grows with every write, so that a read that was overtaken by one is dropped.
    @ObservationIgnored private var writes = 0
    @ObservationIgnored private var writeTask: Task<Void, Never>?

    private init(store: FavoritesStore) {
        self.store = store
    }

    /// The list may be changed (the file is not one this version must not replace).
    var canChange: Bool {
        if case .unreadable? = problem { return false }
        return true
    }

    /// Takes a change into the list and writes it. Nothing happens while the file cannot be replaced.
    func apply(_ change: FavoritesChange) {
        guard canChange else { return }
        pending.append(change)
        list.apply(change)
        persist()
    }

    func waitForWrite() async {
        await writeTask?.value
    }

    /// Reads the file; the waiting changes stay on top of it, and so does the message about a failed write.
    func refresh() async {
        guard writeTask == nil else { return }
        let before = writes
        let store = store
        let state = await OffMain.job { store.read() }.value
        // A write that ran meanwhile is newer than this read.
        guard writeTask == nil, writes == before else { return }
        switch state {
        case .missing:
            adopt(FavoritesList())
        case .list(let list):
            adopt(list)
        case .invalid(let reason):
            pending = []
            base = FavoritesList()
            list = FavoritesList()
            problem = .unreadable(reason)
        }
    }

    /// The file has this list. Without waiting changes the list is the file, so a message goes.
    private func adopt(_ file: FavoritesList) {
        base = file
        recompute()
        if pending.isEmpty { problem = nil }
    }

    private func recompute() {
        var result = base
        for change in pending { result.apply(change) }
        list = result
    }

    /// Writes the waiting changes off the main thread, one batch after another until none is left. Each batch is
    /// applied to the file as it is then (`FavoritesStore.update`), so changes made outside the app are kept. A
    /// batch that fails stays, with the message, and is tried again with the next change. Changes that come while
    /// a batch is written are behind it and are written after it.
    private func persist() {
        guard writeTask == nil else { return }
        writeTask = Task {
            while !pending.isEmpty {
                let batch = pending
                let store = store
                do {
                    let result = try await OffMain.job { try store.update(applying: batch) }.value
                    writes += 1
                    pending.removeFirst(batch.count)
                    adopt(result)
                } catch FavoritesError.unreadable(let reason) {
                    pending = []
                    recompute()
                    problem = .unreadable(reason)
                    break
                } catch {
                    problem = .writeFailed((error as NSError).localizedDescription)
                    break
                }
            }
            writeTask = nil
        }
    }
}
