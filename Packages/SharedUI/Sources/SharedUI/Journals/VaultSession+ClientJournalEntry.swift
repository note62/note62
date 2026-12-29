import Foundation
import MCPKit
import VaultKit

extension VaultSession {
    /// A new entry a program sent over MCP (docs/08, `add_journal_entry`); returns its path. In a protected journal it
    /// is encrypted with the public key, so the journal can stay locked. The errors name no path.
    func addClientJournalEntry(to journal: String, on date: JournalDate, text: String) async throws -> String {
        do {
            return try await createJournalEntry(in: journal, on: date, text: text).path
        } catch JournalError.notFound {
            throw ToolError("Journal not found. List the journals again.")
        } catch JournalError.busy {
            throw ToolError("The journal is being changed in the app. Nothing was written: try again in a moment.")
        } catch JournalError.keysUnavailable, JournalError.locked {
            throw ToolError(NoteWriteConfiguration.entryNeedsApp)
        } catch {
            throw ToolError("The entry could not be written.")
        }
    }
}

// What the MCP server takes from the app for programs (docs/08, "Interface for programs").

extension NoteToolsConfiguration {
    /// `list_favorites` keeps the order chosen in the sidebar, read at every call.
    mutating func followFavoriteOrder(in defaults: UserDefaults) {
        nonisolated(unsafe) let defaults = defaults
        favoriteOrder = { VaultSession.favoriteOrder(in: defaults) }
    }
}

extension NoteWriteConfiguration {
    /// `capture` and `add_journal_entry` write what the window of the quick note and New Entry write.
    @MainActor mutating func takeCaptures(for session: VaultSession) {
        quickNoteName = CaptureDesk.defaultNoteName()
        addJournalEntry = { [weak session] journal, date, text in
            guard let session else { throw ToolError(NoteWriteConfiguration.entryNeedsApp) }
            return try await session.addClientJournalEntry(to: journal, on: date, text: text)
        }
    }
}
