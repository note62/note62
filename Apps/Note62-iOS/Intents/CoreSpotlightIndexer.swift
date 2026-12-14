import CoreSpotlight
import Foundation
import SharedUI
import UniformTypeIdentifiers

/// The system index of Core Spotlight behind ``SpotlightIndexing``: a thin wrapper, the decisions are in
/// `SpotlightPlanner`. The entries of a vault share a domain, so they are removed together.
struct CoreSpotlightIndexer: SpotlightIndexing {
    private var searchable: CSSearchableIndex { CSSearchableIndex.default() }

    func index(_ items: [SpotlightItem]) async throws {
        let entries = items.map { item in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = item.title
            attributes.displayName = item.title
            attributes.contentDescription = item.excerpt
            attributes.keywords = item.tags
            // Without an expiration date the system drops the entry after a month; the vault is built again
            // before this one passes (`SpotlightPlanner.itemRenewal`).
            let entry = CSSearchableItem(
                uniqueIdentifier: item.id, domainIdentifier: SpotlightIdentifier.domain(vault: item.vaultID),
                attributeSet: attributes)
            entry.expirationDate = Date(timeIntervalSinceNow: SpotlightPlanner.itemLifetime)
            return entry
        }
        try await searchable.indexSearchableItems(entries)
    }

    func remove(ids: [String]) async throws {
        try await searchable.deleteSearchableItems(withIdentifiers: ids)
    }

    func removeAll(vault: UUID) async throws {
        try await searchable.deleteSearchableItems(withDomainIdentifiers: [SpotlightIdentifier.domain(vault: vault)])
    }
}

/// The one synchronizer of the app (every window shares it; it serializes the runs per vault) and the setting that
/// drives it.
@MainActor
enum SpotlightService {
    static let vaultsKey = "spotlight.vaults"

    static let synchronizer = SpotlightSynchronizer(
        indexer: CoreSpotlightIndexer(), settings: { settings() }, registry: DefaultsSpotlightVaultRegistry(),
        store: FileSpotlightStateStore(directory: stateDirectory))

    /// What the app remembers of the index between launches; a cache, which the system may clear (the next launch
    /// then makes the entries again).
    private static var stateDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("Spotlight", isDirectory: true)
    }

    /// What the user chose; the defaults (everything indexed) when nothing is stored.
    static func settings(_ defaults: UserDefaults = .standard) -> SpotlightSettings {
        SpotlightSettingsStore.load(defaults)
    }

    /// Called for every change of the defaults, by every window: the synchronizer compares with what the system
    /// index matches and handles a change once, for all vaults and windows.
    static func settingsMayHaveChanged() {
        Task { await synchronizer.settingsDidChange() }
    }

    /// Takes the entries of vaults that left the list out of Spotlight (at start, and when one is removed).
    static func reconcile(_ model: AppModel) {
        let known = Set(model.recents.map(\.id))
        Task { await synchronizer.reconcile(knownVaults: known) }
    }

    static func remove(_ vaults: [UUID]) {
        Task { for vault in vaults { await synchronizer.removeVault(vault) } }
    }

    /// A window changed its vault (or closed): the vault it showed is settled, the new one is synced.
    static func sync(_ session: VaultSession?) {
        Task {
            await synchronizer.settleClosedVaults()
            if let session { await synchronizer.sync(session) }
        }
    }

    /// A window went away: its vault is checked against the disk once more.
    static func windowClosed() {
        Task { await synchronizer.settleClosedVaults() }
    }
}

/// The vaults with entries in Spotlight, in the defaults (not in a vault), so a change of the settings reaches a vault
/// that is closed.
@MainActor
final class DefaultsSpotlightVaultRegistry: SpotlightVaultRegistry {
    private let defaults = UserDefaults.standard

    func vaults() -> Set<UUID> {
        Set((defaults.stringArray(forKey: SpotlightService.vaultsKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    func add(_ vault: UUID) { store(vaults().union([vault])) }
    func remove(_ vault: UUID) { store(vaults().subtracting([vault])) }

    private func store(_ vaults: Set<UUID>) {
        defaults.set(vaults.map(\.uuidString).sorted(), forKey: SpotlightService.vaultsKey)
    }
}
