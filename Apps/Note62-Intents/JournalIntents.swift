import AppIntents
import SharedUI

/// A journal as Shortcuts and Siri know it (docs/10). A protected one is there only when the person allowed it.
struct JournalEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Journal"
    static let defaultQuery = JournalEntityQuery()

    /// ``IntentNoteID`` as text.
    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

/// Finds journals for a parameter. Their names are for the unlocked device only, like those of notes.
struct JournalEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [JournalEntity] {
        guard IntentPlatform.isUnlocked else {
            return identifiers.map { JournalEntity(id: $0, name: String(localized: "Journal")) }
        }
        let ids = identifiers.compactMap(IntentNoteID.init)
        var found: [String: JournalEntity] = [:]
        for vault in Set(ids.map(\.vault)) {
            let wanted = ids.filter { $0.vault == vault }
            do {
                let journals = try await performInBackground(vault: vault, writes: false) {
                    await $0.intentJournals(with: wanted, settings: IntentPlatform.exclusions())
                }
                for journal in journals {
                    found[journal.id.string] = JournalEntity(id: journal.id.string, name: journal.name)
                }
            } catch let error as NoteIntentError where error.failure == .noVault {
                continue
            }
        }
        return identifiers.compactMap { found[$0] }
    }

    @MainActor func entities(matching string: String) async throws -> [JournalEntity] {
        guard IntentPlatform.isUnlocked else { return [] }
        return try await performInBackground(writes: false) {
            await $0.intentJournals(matching: string, settings: IntentPlatform.exclusions())
                .map { JournalEntity(id: $0.id.string, name: $0.name) }
        }
    }

    @MainActor func suggestedEntities() async throws -> [JournalEntity] {
        try await entities(matching: "")
    }
}

struct NewJournalEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "New Journal Entry"
    static let description = IntentDescription(
        "Writes a new entry of today to a journal. A locked journal stays locked.")
    static let supportedModes: IntentModes = .background
    /// The journal is chosen by its name, and names are for the unlocked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Text") var text: String
    @Parameter(title: "Journal") var journal: JournalEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Write \(\.$text) to \(\.$journal)")
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let id = IntentNoteID(journal.id) else { throw NoteIntentError(failure: .journalGone) }
        _ = try await performInBackground(vault: id.vault, writes: true) {
            try await $0.intentAddJournalEntry(text, to: id, settings: IntentPlatform.exclusions())
        }
        return .result(dialog: "The entry was written.")
    }
}
