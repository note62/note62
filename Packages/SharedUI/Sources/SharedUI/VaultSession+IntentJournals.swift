import Foundation
import LockKit
import VaultKit

// New Journal Entry of Shortcuts and Siri (docs/10, "App Intents"). It only writes: nothing of a journal is read and a
// protected one stays locked. The name of a protected journal is offered only when the person allowed it for that
// journal on this device.

/// The protected journals a person allowed Shortcuts to offer by name, in the defaults of the device (never in the
/// vault): the paths by the ID of the vault.
enum IntentJournalStore {
    static let key = "shortcuts.journals"

    static func journals(of vault: UUID, _ defaults: UserDefaults) -> [String] {
        (defaults.dictionary(forKey: key) as? [String: [String]])?[vault.uuidString] ?? []
    }

    static func save(_ journals: [String], of vault: UUID, _ defaults: UserDefaults) {
        var stored = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        guard journals != stored[vault.uuidString] ?? [] else { return }
        stored[vault.uuidString] = journals.isEmpty ? nil : journals
        defaults.set(stored, forKey: key)
    }

    static func isSame(_ one: String, _ other: String) -> Bool {
        VaultPath.components(one).map(VaultPath.folded) == VaultPath.components(other).map(VaultPath.folded)
    }
}

/// A journal as Shortcuts shows it.
public struct IntentJournal: Sendable, Equatable, Identifiable {
    /// A journal has no stable ID, so it is remembered by its path.
    public let id: IntentNoteID
    public let name: String
}

extension VaultSession {
    // MARK: - The switch

    /// Whether Shortcuts may offer the protected journal `journal` by name on this device; off by default.
    public func offersInShortcuts(_ journal: String) -> Bool {
        guard let preferences else { return false }
        return IntentJournalStore.journals(of: vault.id, preferences)
            .contains { IntentJournalStore.isSame($0, journal) }
    }

    public func setOffersInShortcuts(_ isOn: Bool, _ journal: String) {
        guard let preferences else { return }
        let others = IntentJournalStore.journals(of: vault.id, preferences)
            .filter { !IntentJournalStore.isSame($0, journal) }
        IntentJournalStore.save(isOn ? (others + [journal]).sorted() : others, of: vault.id, preferences)
    }

    /// The switch follows a journal that is renamed or moved in the app.
    func moveJournalsOfShortcuts(_ moves: [(from: String, to: String)]) {
        guard let preferences else { return }
        let journals = IntentJournalStore.journals(of: vault.id, preferences)
        IntentJournalStore.save(journals.map { Self.moved($0, by: moves) }, of: vault.id, preferences)
    }

    // MARK: - Offering

    /// The journals that fit `query` (all for an empty one), by name. While it is not known which folders are journals
    /// or protected, none.
    public func intentJournals(
        matching query: String = "", settings: SpotlightSettings = SpotlightSettings()
    ) async -> [IntentJournal] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let journals = (try? await journalsForIntents(settings)) ?? []
        return journals.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
            .map { IntentJournal(id: .path(vault: vault.id, path: $0.path), name: $0.name) }
    }

    /// The journals of identifiers that are there and still offered; the others are left out.
    public func intentJournals(
        with ids: [IntentNoteID], settings: SpotlightSettings = SpotlightSettings()
    ) async -> [IntentJournal] {
        let offered = await intentJournals(settings: settings)
        return ids.compactMap { id in offered.first { $0.id == id } }
    }

    /// - Throws: ``NoteIntentFailure/protectionUnclear``.
    private func journalsForIntents(_ settings: SpotlightSettings) async throws -> [Journal] {
        let list = await journalList()
        guard !list.isDamaged, let closed = foldersClosedToIntents() else {
            throw NoteIntentFailure.protectionUnclear
        }
        return list.journals.compactMap { journal in
            // Without the protection, which the switch decides about: only hidden and excluded folders.
            guard Self.isOffered(VaultPath.join(journal.path, "a.md"), closed: [], settings: settings) else {
                return nil
            }
            let isProtected =
                journal.isProtected || LockedFolderStorage.isLocked(folder: journal.path, among: closed)
            guard !isProtected || offersInShortcuts(journal.path) else { return nil }
            return Journal(path: journal.path, isProtected: isProtected)
        }
    }

    // MARK: - Writing

    /// Writes `text` as a new entry of today. In a protected journal it is encrypted and the journal stays locked.
    /// - Returns: the path of the entry.
    @discardableResult
    public func intentAddJournalEntry(
        _ text: String, to id: IntentNoteID, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteIntentFailure.empty }
        guard let today = JournalDate(now()) else { throw NoteIntentFailure.failed }
        guard case .path(let vaultID, let path) = id, vaultID == vault.id,
            let journal = try await journalsForIntents(settings).first(where: { $0.path == path })
        else { throw NoteIntentFailure.journalGone }
        // Protected by its mark, but this session does not know it: it would be written readable.
        if journal.isProtected, case .some(.none) = keyForNewNote(in: path) {
            throw NoteIntentFailure.protectionUnclear
        }
        do {
            return try await createJournalEntry(in: path, on: today, text: text).path
        } catch JournalError.notFound {
            throw NoteIntentFailure.journalGone
        } catch JournalError.keysUnavailable, JournalError.locked {
            // Without the marks nothing says whether a key is needed.
            throw isProtectionUnclear(of: path) ? NoteIntentFailure.protectionUnclear : .journalKeysMissing
        } catch {
            throw NoteIntentFailure.failed
        }
    }
}
