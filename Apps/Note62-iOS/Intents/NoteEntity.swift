import AppIntents
import SharedUI
import UIKit

/// A note as Shortcuts and Siri know it (docs/10, "App Intents"). What may be offered, and whether a note may still be
/// used when it comes back, is `VaultSession+IntentNotes.swift`, tested without the system.
struct NoteEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    static let defaultQuery = NoteEntityQuery()

    /// ``IntentNoteID`` as text.
    let id: String
    // Its full name: SharedUI has a `Property` too.
    @EntityProperty(title: "Title") var title: String
    let folder: String

    init(_ note: IntentNote) {
        id = note.id.string
        folder = note.folder
        title = note.title
    }

    /// A note whose name is not said: the device is locked.
    init(unnamed id: String) {
        self.id = id
        folder = ""
        title = String(localized: "Note")
    }

    var displayRepresentation: DisplayRepresentation {
        folder.isEmpty
            ? DisplayRepresentation(title: "\(title)")
            : DisplayRepresentation(title: "\(title)", subtitle: "\(folder)")
    }
}

/// Finds notes for a parameter: the list, the search and the notes a finished shortcut remembers. The names of notes
/// are for the unlocked device only; a query has no authentication policy, so it asks by itself.
struct NoteEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [NoteEntity] {
        guard UIApplication.shared.isProtectedDataAvailable else { return identifiers.map(NoteEntity.init(unnamed:)) }
        let ids = identifiers.compactMap(IntentNoteID.init)
        var found: [String: NoteEntity] = [:]
        for vault in Set(ids.map(\.vault)) {
            let wanted = ids.filter { $0.vault == vault }
            do {
                let notes = try await performInBackground(vault: vault, needsIndex: true, writes: false) {
                    await $0.intentNotes(with: wanted, settings: SpotlightService.settings())
                }
                for note in notes { found[note.id.string] = NoteEntity(note) }
            } catch let error as NoteIntentError where error.failure == .noVault {
                // The vault was removed from the app: its notes are gone, the others are not.
                continue
            }
        }
        return identifiers.compactMap { found[$0] }
    }

    @MainActor func entities(matching string: String) async throws -> [NoteEntity] {
        guard UIApplication.shared.isProtectedDataAvailable else { return [] }
        return try await performInBackground(needsIndex: true, writes: false) {
            await $0.intentNotes(matching: string, settings: SpotlightService.settings()).map(NoteEntity.init)
        }
    }

    @MainActor func suggestedEntities() async throws -> [NoteEntity] {
        try await entities(matching: "")
    }
}
