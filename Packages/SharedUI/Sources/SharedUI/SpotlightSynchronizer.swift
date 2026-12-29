import Foundation
import IndexKit
import LockKit
import VaultKit

/// The system index as the synchronizer sees it. The app implements it with Core Spotlight; the tests with a list.
public protocol SpotlightIndexing: Sendable {
    /// Adds the entries or replaces the ones with the same identifier.
    func index(_ items: [SpotlightItem]) async throws
    /// Removes the entries with these identifiers.
    func remove(ids: [String]) async throws
    /// Removes every entry of a vault.
    func removeAll(vault: UUID) async throws
}

/// The vaults that have entries in the system index, kept outside the vaults (and outside this launch), so a change of
/// the settings can reach a vault that is not open any more.
@MainActor
public protocol SpotlightVaultRegistry: AnyObject {
    func vaults() -> Set<UUID>
    func add(_ vault: UUID)
    func remove(_ vault: UUID)
}

/// The registry of tests and of a host that does not persist.
@MainActor
public final class MemorySpotlightVaultRegistry: SpotlightVaultRegistry {
    private var stored: Set<UUID> = []
    public init(_ vaults: Set<UUID> = []) { stored = vaults }
    public func vaults() -> Set<UUID> { stored }
    public func add(_ vault: UUID) { stored.insert(vault) }
    public func remove(_ vault: UUID) { stored.remove(vault) }
}

/// Keeps the system index of the notes current (docs/10, "Spotlight"): after every change of the search index of a
/// vault (and of the settings) it asks ``SpotlightPlanner`` what is different and sends only that to the system.
///
/// The system keeps its index, this object does not keep its state: the state of a vault is saved in a
/// ``SpotlightStateStoring`` when a run ends and discarded before the next write to the system, so a saved state is
/// always complete. The first run for a vault in a launch continues from it and sends only the difference; without
/// one (first launch, a run cut short, a cleared cache) it removes what an earlier launch left and indexes everything
/// again.
///
/// The settings apply to every vault: ``settingsDidChange()`` also takes the entries out of vaults that are not open
/// any more (by the identifiers of the entries made in this launch; for vaults only the registry knows, all their
/// entries go, and the first run after the vault is opened makes them again).
@MainActor
public final class SpotlightSynchronizer {
    private struct Tracked {
        weak var session: VaultSession?
        /// Kept apart from the session, which may be gone when the vault has to be settled.
        let vault: UUID

        init(session: VaultSession) {
            self.session = session
            vault = session.vault.id
        }
    }

    private let indexer: any SpotlightIndexing
    private let settings: @MainActor () -> SpotlightSettings
    private let registry: any SpotlightVaultRegistry
    private let store: any SpotlightStateStoring
    private let now: @Sendable () -> Date
    /// Per vault: when it was last built from scratch (every entry is at least this young).
    private var builtAt: [UUID: Date] = [:]
    /// Per vault: the identifier of every entry made and the fingerprint it was made from.
    private var states: [UUID: [String: String]] = [:]
    /// The operations asked for per vault and not started yet. Everything that touches the system index of a vault
    /// (a sync, a cleanup, the removal of the vault) goes through this queue and runs one at a time, so no operation
    /// overlaps another and `states` always says what the index holds.
    private var queues: [UUID: [Operation]] = [:]
    private var running: Set<UUID> = []
    /// Closed vaults whose entries have to be cleaned after a change of the settings and were not yet (a failed
    /// cleanup stays here, so the next notification tries again).
    private var pendingCleanups: Set<UUID> = []
    /// The folder of every vault that has entries, so the protection of notes can be read from the disk even after the
    /// last window of the vault closed.
    private var handles: [UUID: Vault] = [:]
    /// Vaults whose entries could not be checked or removed after a change of protection: everything of them goes
    /// as soon as the index allows, before anything else is done for the vault.
    private var pendingPurges: Set<UUID> = []
    /// Closed vaults whose entries were all checked after their last window went (a new window clears the mark).
    private var settledClosed: Set<UUID> = []
    /// Every session that asked for a run (weakly), so a change of the settings reaches all open windows.
    private var tracked: [Tracked] = []
    /// The settings the system index matches.
    private var applied: SpotlightSettings

    private enum Operation {
        case sync(Tracked)
        /// Take out what the settings do not allow (a vault that is not open).
        case cleanup
        /// Check everything the vault has in the index against the disk (its last window is gone).
        case settleClosed
        /// Take out everything and forget the vault.
        case removeVault
    }

    /// Entries are sent in batches of this size, so a large vault does not hold all the excerpts at once.
    static let batchSize = 200

    public init(
        indexer: any SpotlightIndexing, settings: @escaping @MainActor () -> SpotlightSettings,
        registry: any SpotlightVaultRegistry = MemorySpotlightVaultRegistry(),
        store: any SpotlightStateStoring = MemorySpotlightStateStore(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.indexer = indexer
        self.settings = settings
        self.registry = registry
        self.store = store
        self.now = now
        applied = settings()
    }

    /// Brings the system index of the vault of `session` up to date. A call that comes while an operation of the vault
    /// is going on is queued and served by it before the vault is released (by the newest live session, when the
    /// session that started the work ended meanwhile).
    public func sync(_ session: VaultSession) async {
        track(session)
        await submit(.sync(Tracked(session: session)), vault: session.vault.id)
    }

    /// Takes every entry of the vault out of the system index and forgets it (a vault the user removed from the app).
    public func removeVault(_ vault: UUID) async {
        await submit(.removeVault, vault: vault)
    }

    /// Takes out of the system index every vault the app does not know any more (not in `known`, the vaults of the
    /// list the user keeps): the ones removed while the app was not running, or whose list entry was lost. Open vaults
    /// are never touched. Called at every start; a vault that is known is indexed again when it is opened.
    public func reconcile(knownVaults known: Set<UUID>) async {
        tracked.removeAll { $0.session == nil }
        let open = Set(tracked.compactMap(\.session).filter { !$0.isStopped }.map(\.vault.id))
        for vault in Set(states.keys).union(registry.vaults()).subtracting(known).subtracting(open) {
            await removeVault(vault)
        }
    }

    /// Applies a change of the settings to every vault: the entries of vaults that are not open go away, the open
    /// ones are synced. Does nothing when the settings are those the index matches (and no cleanup is left over from
    /// a failure), and the change is not used up by the first caller: it is handled once for all vaults.
    public func settingsDidChange() async {
        let new = settings()
        guard new != applied || !pendingCleanups.isEmpty else { return }
        let changed = new != applied
        applied = new
        tracked.removeAll { $0.session == nil }
        let live = tracked.compactMap(\.session).filter { !$0.isStopped }
        let open = Set(live.map(\.vault.id))
        let known = Set(states.keys).union(registry.vaults()).subtracting(open)
        if changed { pendingCleanups.formUnion(known) }
        for vault in pendingCleanups.intersection(known) { await submit(.cleanup, vault: vault) }
        for session in live { await sync(session) }
    }

    private func hasLiveSession(for vault: UUID) -> Bool {
        tracked.contains { $0.session.map { !$0.isStopped && $0.vault.id == vault } ?? false }
    }

    private func track(_ session: VaultSession) {
        tracked.removeAll { $0.session == nil || $0.session === session }
        tracked.append(Tracked(session: session))
        settledClosed.remove(session.vault.id)
    }

    /// Queues `operation`; the caller that finds the vault idle becomes its worker and runs the queue until it is
    /// empty, including what arrives while an operation is suspended in the system index.
    private func submit(_ operation: Operation, vault: UUID) async {
        queues[vault, default: []].append(operation)
        guard running.insert(vault).inserted else { return }
        defer { running.remove(vault) }
        while let batch = queues.removeValue(forKey: vault), !batch.isEmpty {
            if pendingPurges.contains(vault) { await removeEverything(of: vault) }
            var sessions: [VaultSession] = []
            var wantsCleanup = false
            var removesVault = false
            var settlesClosed = false
            for operation in batch {
                switch operation {
                case .sync(let entry): if let session = entry.session, !session.isStopped { sessions.append(session) }
                case .cleanup: wantsCleanup = true
                case .removeVault: removesVault = true
                case .settleClosed: settlesClosed = true
                }
            }
            if removesVault {
                await removeEverything(of: vault)
                continue
            }
            if wantsCleanup { await cleanup(vault) }
            var published: [String] = []
            if let session = sessions.last { published = await run(session, vault: vault) }
            // What was captured before a change of protection (a note locked, a folder locked or excluded, a note
            // deleted or renamed) may have been published after it: check it against the disk now, also when the
            // window that started the run is gone.
            await settle(vault, published: published, full: settlesClosed || !hasLiveSession(for: vault))
        }
    }

    private func cleanup(_ vault: UUID) async {
        // An open vault is brought in line by its sync, and nothing is cleaned under a window that shows it.
        if hasLiveSession(for: vault) {
            pendingCleanups.remove(vault)
            return
        }
        if states[vault] != nil {
            if await removeDisallowed(from: vault) { pendingCleanups.remove(vault) }
        } else {
            // Known only from an earlier launch: all of it goes, the first run after it is opened makes it again.
            if await removeEverything(of: vault) { pendingCleanups.remove(vault) }
        }
    }

    /// The note is a plain note on the disk now (not deleted, renamed or locked).
    private nonisolated static func isPlainNote(_ path: String, in root: URL) -> Bool {
        let manager = FileManager.default
        let file = root.path + "/" + path
        return manager.fileExists(atPath: file) && !manager.fileExists(atPath: file + "." + LockedFile.pathExtension)
    }

    /// Removes from the system index what must not be there: what the settings do not allow, what is in a locked
    /// folder and, for the entries just `published`, the notes that are not plain notes any more. When that cannot be
    /// done (the index refuses), the whole vault is purged as soon as possible.
    private func settle(_ vault: UUID, published: [String], full: Bool) async {
        if pendingPurges.contains(vault) {
            await removeEverything(of: vault)
            return
        }
        guard let state = states[vault] else { return }
        // Without the folder of the vault nothing can be compared with the disk: the safe thing is to clear it.
        guard let handle = handles[vault] else {
            if !state.isEmpty { await purge(vault) }
            return
        }
        // With no window left this is the last chance to look at everything the index holds (entries of earlier
        // runs too, a note may have been locked since); with a window, the entries just published are enough, the
        // rest follows the changes of its index.
        let toCheck = full ? Array(state.keys) : published.filter { state[$0] != nil }
        let settings = settings()
        let root = handle.rootURL
        let ids = await OffMain.job {
            let folders = Set(
                toCheck.compactMap { SpotlightIdentifier.parse($0).map { VaultPath.parent(of: $0.path) } })
            let locked = FolderProtection(vault: handle).marks().resolved(among: folders).folders
            return SpotlightPlanner.idsToRemove(
                indexed: toCheck, settings: settings, lockedFolders: locked,
                isPresent: { Self.isPlainNote($0, in: root) })
        }.value
        guard !ids.isEmpty else {
            if full { settledClosed.insert(vault) }
            return
        }
        await discardSaved(vault)
        do {
            try await indexer.remove(ids: ids)
            for id in ids { states[vault]?[id] = nil }
            await saveState(vault)
            if full { settledClosed.insert(vault) }
        } catch {
            await purge(vault)
        }
    }

    private func purge(_ vault: UUID) async {
        pendingPurges.insert(vault)
        await removeEverything(of: vault)
    }

    /// Looks at the vaults whose last window is gone (closed, or switched to another vault) and takes out of the index
    /// every entry whose note is protected, gone or excluded by now. Called whenever the window of a vault changes.
    public func settleClosedVaults() async {
        tracked.removeAll { $0.session == nil && !states.keys.contains($0.vault) }
        for vault in Set(tracked.map(\.vault)) where !hasLiveSession(for: vault) && !settledClosed.contains(vault) {
            guard states[vault] != nil else { continue }
            await submit(.settleClosed, vault: vault)
        }
    }

    /// Takes out of the system index what the settings do not allow; `states` follows what the index confirmed.
    private func removeDisallowed(from vault: UUID) async -> Bool {
        await settle(vault, published: [], full: !hasLiveSession(for: vault))
        return !pendingPurges.contains(vault)
    }

    @discardableResult
    private func removeEverything(of vault: UUID) async -> Bool {
        // Whatever the system does with the call, the saved state does not describe the index afterwards.
        await discardSaved(vault)
        do {
            try await indexer.removeAll(vault: vault)
            states[vault] = nil
            builtAt[vault] = nil
            registry.remove(vault)
            pendingCleanups.remove(vault)
            pendingPurges.remove(vault)
            handles[vault] = nil
            return true
        } catch {
            return false
        }
    }

    /// One run for the vault. Returns the identifiers of the entries it published, for ``settle(_:published:)``.
    private func run(_ session: VaultSession, vault: UUID) async -> [String] {
        guard !session.isStopped, let index = session.index else { return [] }
        handles[vault] = session.vault
        let settings = settings()
        // The entries expire (``SpotlightPlanner/itemLifetime``): long before that the vault is built again.
        if let built = builtAt[vault], isStale(built) { states[vault] = nil }
        if states[vault] == nil {
            if let saved = await loadSaved(vault), !isStale(saved.built) {
                states[vault] = saved.entries
                builtAt[vault] = saved.built
            } else {
                do { try await indexer.removeAll(vault: vault) } catch { return [] }
                states[vault] = [:]
                builtAt[vault] = now()
                await saveState(vault)
            }
            registry.add(vault)
        }
        // A search index that cannot be read now says nothing: no entry is removed because of that.
        guard let candidates = settings.isEnabled ? await Self.candidates(index: index) : [] else { return [] }
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: candidates, lockedFolders: session.markedFolders, settings: settings,
            indexed: states[vault] ?? [:])
        guard !plan.isEmpty, !session.isStopped else { return [] }
        await discardSaved(vault)
        let published = await apply(plan, session: session, vault: vault)
        // After a failure the vault is purged (and the state discarded) and nothing is saved.
        if !pendingPurges.contains(vault) { await saveState(vault) }
        return published
    }

    /// Sends the plan to the system index. Returns the identifiers of the entries it published.
    private func apply(_ plan: SpotlightPlan, session: VaultSession, vault: UUID) async -> [String] {
        if !plan.toRemove.isEmpty {
            do { try await indexer.remove(ids: plan.toRemove) } catch { return [] }
            for id in plan.toRemove { states[vault]?[id] = nil }
        }
        let reader = session.vault
        var published: [String] = []
        for start in stride(from: 0, to: plan.toIndex.count, by: Self.batchSize) {
            let batch = Array(plan.toIndex[start..<min(start + Self.batchSize, plan.toIndex.count)])
            let items = await OffMain.job { Self.items(vault: vault, batch: batch, reader: reader) }.value
            guard !items.isEmpty, !session.isStopped else { continue }
            do {
                try await indexer.index(items)
            } catch {
                // What the system took before it failed is unknown: it cannot be checked, so the vault is purged.
                pendingPurges.insert(vault)
                return published
            }
            for item in items {
                states[vault]?[item.id] = item.fingerprint
                published.append(item.id)
            }
        }
        return published
    }

    private func isStale(_ built: Date) -> Bool {
        now().timeIntervalSince(built) > SpotlightPlanner.itemRenewal
    }

    private func loadSaved(_ vault: UUID) async -> SpotlightSavedState? {
        let store = store
        return await OffMain.job { store.load(vault: vault) }.value
    }

    private func saveState(_ vault: UUID) async {
        guard let entries = states[vault], let built = builtAt[vault] else { return }
        let state = SpotlightSavedState(entries: entries, built: built)
        let store = store
        await OffMain.job { store.save(state, vault: vault) }.value
    }

    private func discardSaved(_ vault: UUID) async {
        let store = store
        await OffMain.job { store.discard(vault: vault) }.value
    }

    /// The notes of the search index with their tags.
    static func candidates(index: VaultIndex) async -> [SpotlightCandidate]? {
        guard let notes = try? await index.notes(), let uses = try? await index.tagUses() else { return nil }
        var tags: [String: [String]] = [:]
        for use in uses { tags[VaultPath.normalized(use.path), default: []].append(use.name) }
        return notes.map {
            SpotlightCandidate(
                path: $0.path, title: $0.title, tags: tags[VaultPath.normalized($0.path)] ?? [], hash: $0.hash)
        }
    }

    /// Reads the notes of a batch. A note that cannot be read now (moved, being written) is left out and tried again
    /// at the next run.
    nonisolated static func items(vault: UUID, batch: [SpotlightCandidate], reader: Vault) -> [SpotlightItem] {
        batch.compactMap { candidate in
            guard let text = try? reader.readNote(at: candidate.path, maxBytes: 2_000_000) else { return nil }
            return SpotlightPlanner.item(vault: vault, candidate: candidate, text: text)
        }
    }
}
