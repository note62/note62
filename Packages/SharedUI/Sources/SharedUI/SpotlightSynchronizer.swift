import Foundation
import IndexKit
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
/// The first run for a vault in a launch removes what an earlier launch left (the system keeps its index, this object
/// does not keep its state), then indexes everything again.
///
/// The settings apply to every vault: ``settingsDidChange()`` also takes the entries out of vaults that are not open
/// any more (by the identifiers of the entries made in this launch; for vaults only the registry knows, all their
/// entries go, and the first run after the vault is opened makes them again).
@MainActor
public final class SpotlightSynchronizer {
    private struct Tracked {
        weak var session: VaultSession?
    }

    private let indexer: any SpotlightIndexing
    private let settings: @MainActor () -> SpotlightSettings
    private let registry: any SpotlightVaultRegistry
    /// Per vault: the identifier of every entry made and the fingerprint it was made from.
    private var states: [UUID: [String: String]] = [:]
    private var running: Set<UUID> = []
    /// Sessions that asked for a run while one was going on, per vault: the run may end with its own session, and
    /// then one of these carries on.
    private var waiting: [UUID: [Tracked]] = [:]
    /// Closed vaults whose cleanup was asked for while a run of the vault was going on: it is done when that run ends,
    /// so it sees every entry the run made.
    private var cleanupAfterRun: Set<UUID> = []
    /// Every session that asked for a run (weakly), so a change of the settings reaches all open windows.
    private var tracked: [Tracked] = []
    /// The settings the system index matches.
    private var applied: SpotlightSettings

    /// Entries are sent in batches of this size, so a large vault does not hold all the excerpts at once.
    static let batchSize = 200

    public init(
        indexer: any SpotlightIndexing, settings: @escaping @MainActor () -> SpotlightSettings,
        registry: any SpotlightVaultRegistry = MemorySpotlightVaultRegistry()
    ) {
        self.indexer = indexer
        self.settings = settings
        self.registry = registry
        applied = settings()
    }

    /// Brings the system index of the vault of `session` up to date. A call that comes while a run is going on is
    /// kept (with its session) and served by that run or, when the run's own session ended meanwhile, by the next
    /// live one.
    public func sync(_ session: VaultSession) async {
        let vault = session.vault.id
        track(session)
        guard !running.contains(vault) else {
            waiting[vault, default: []].append(Tracked(session: session))
            return
        }
        running.insert(vault)
        defer { running.remove(vault) }
        var current: VaultSession? = session
        while let active = current {
            if !active.isStopped { await run(active, vault: vault) }
            let queued = takeWaiting(vault)
            if !queued.isEmpty {
                current = active.isStopped ? queued.last : active
                continue
            }
            // The settings changed while the run went on and no window shows the vault now: clean up what the run
            // made. Requests that come while the cleanup is suspended are served before the vault is released.
            if cleanupAfterRun.remove(vault) != nil, !hasLiveSession(for: vault) {
                _ = await clear(vault: vault, settings: settings())
            }
            current = takeWaiting(vault).last
        }
    }

    private func takeWaiting(_ vault: UUID) -> [VaultSession] {
        (waiting.removeValue(forKey: vault) ?? []).compactMap(\.session).filter { !$0.isStopped }
    }

    /// Applies a change of the settings to every vault: the entries of vaults that are not open go away, the open
    /// ones are synced. Does nothing when the settings are those the index matches, and the change is not used up
    /// by the first caller: it is handled once for all vaults.
    public func settingsDidChange() async {
        let new = settings()
        guard new != applied else { return }
        tracked.removeAll { $0.session == nil }
        let live = tracked.compactMap(\.session).filter { !$0.isStopped }
        let open = Set(live.map(\.vault.id))
        var complete = true
        for vault in Set(states.keys).union(registry.vaults()).subtracting(open) {
            if running.contains(vault) {
                // Not now: the run may still publish entries that `states` does not hold yet.
                cleanupAfterRun.insert(vault)
                continue
            }
            let cleared = await clear(vault: vault, settings: new)
            complete = complete && cleared
        }
        // A failed removal leaves the old settings in place, so the next notification tries again.
        if complete { applied = new }
        for session in live { await sync(session) }
    }

    /// Forgets what was indexed for the vaults (the next run removes the entries and makes them again).
    public func reset() { states = [:] }

    private func hasLiveSession(for vault: UUID) -> Bool {
        tracked.contains { $0.session.map { !$0.isStopped && $0.vault.id == vault } ?? false }
    }

    private func track(_ session: VaultSession) {
        tracked.removeAll { $0.session == nil || $0.session === session }
        tracked.append(Tracked(session: session))
    }

    /// Takes out of the system index what `settings` do not allow, for a vault that is not open.
    private func clear(vault: UUID, settings: SpotlightSettings) async -> Bool {
        do {
            if let state = states[vault] {
                let ids = SpotlightPlanner.idsToRemove(indexed: Array(state.keys), settings: settings)
                if !ids.isEmpty { try await indexer.remove(ids: ids) }
                for id in ids { states[vault]?[id] = nil }
            } else {
                try await indexer.removeAll(vault: vault)
                registry.remove(vault)
            }
            return true
        } catch {
            return false
        }
    }

    private func run(_ session: VaultSession, vault: UUID) async {
        guard !session.isStopped, let index = session.index else { return }
        let settings = settings()
        if states[vault] == nil {
            do { try await indexer.removeAll(vault: vault) } catch { return }
            states[vault] = [:]
            registry.add(vault)
        }
        // A search index that cannot be read now says nothing: no entry is removed because of that.
        guard let candidates = settings.isEnabled ? await Self.candidates(index: index) : [] else { return }
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: candidates, lockedFolders: session.markedFolders, settings: settings,
            indexed: states[vault] ?? [:])
        guard !plan.isEmpty, !session.isStopped else { return }
        if !plan.toRemove.isEmpty {
            do { try await indexer.remove(ids: plan.toRemove) } catch { return }
            for id in plan.toRemove { states[vault]?[id] = nil }
        }
        let reader = session.vault
        for start in stride(from: 0, to: plan.toIndex.count, by: Self.batchSize) {
            let batch = Array(plan.toIndex[start..<min(start + Self.batchSize, plan.toIndex.count)])
            let items = await OffMain.job { Self.items(vault: vault, batch: batch, reader: reader) }.value
            guard !items.isEmpty, !session.isStopped else { continue }
            do { try await indexer.index(items) } catch { return }
            for item in items { states[vault]?[item.id] = item.fingerprint }
        }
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
