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
            return CSSearchableItem(
                uniqueIdentifier: item.id, domainIdentifier: SpotlightIdentifier.domain(vault: item.vaultID),
                attributeSet: attributes)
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
    static let settingsKey = "spotlight.settings"

    static let synchronizer = SpotlightSynchronizer(indexer: CoreSpotlightIndexer(), settings: { settings() })

    /// What the user chose; the defaults (everything indexed) when nothing is stored.
    static func settings(_ defaults: UserDefaults = .standard) -> SpotlightSettings {
        guard let data = defaults.data(forKey: settingsKey),
            let stored = try? JSONDecoder().decode(SpotlightSettings.self, from: data)
        else { return SpotlightSettings() }
        return stored
    }

    private static var lastSettings = settings()

    /// Called for every change of the defaults: syncs only when the setting of Spotlight is another one.
    static func settingsMayHaveChanged(_ session: VaultSession?) {
        let current = settings()
        guard current != lastSettings else { return }
        lastSettings = current
        sync(session)
    }

    static func sync(_ session: VaultSession?) {
        guard let session else { return }
        Task { await synchronizer.sync(session) }
    }
}
