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

/// Keeps the system index of the notes current (docs/10, "Spotlight"): after every change of the search index of a
/// vault (and of the settings) it asks ``SpotlightPlanner`` what is different and sends only that to the system.
///
/// The first run for a vault in a launch removes what an earlier launch left (the system keeps its index, this object
/// does not keep its state), then indexes everything again.
@MainActor
public final class SpotlightSynchronizer {
    private let indexer: any SpotlightIndexing
    private let settings: @MainActor () -> SpotlightSettings
    /// Per vault: the identifier of every entry made and the fingerprint it was made from.
    private var states: [UUID: [String: String]] = [:]
    private var running: Set<UUID> = []
    private var again: Set<UUID> = []

    /// Entries are sent in batches of this size, so a large vault does not hold all the excerpts at once.
    static let batchSize = 200

    public init(indexer: any SpotlightIndexing, settings: @escaping @MainActor () -> SpotlightSettings) {
        self.indexer = indexer
        self.settings = settings
    }

    /// Brings the system index of the vault of `session` up to date. A call that comes while a run is going on is
    /// merged into one more run.
    public func sync(_ session: VaultSession) async {
        let vault = session.vault.id
        guard !running.contains(vault) else {
            again.insert(vault)
            return
        }
        running.insert(vault)
        defer { running.remove(vault) }
        repeat {
            again.remove(vault)
            await run(session, vault: vault)
        } while again.contains(vault) && !session.isStopped
    }

    /// Forgets what was indexed for the vaults (the next run removes the entries and makes them again).
    public func reset() { states = [:] }

    private func run(_ session: VaultSession, vault: UUID) async {
        guard !session.isStopped, let index = session.index else { return }
        let settings = settings()
        if states[vault] == nil {
            do { try await indexer.removeAll(vault: vault) } catch { return }
            states[vault] = [:]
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
