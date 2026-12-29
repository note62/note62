import Foundation
import Observation
import VaultKit

/// The empty field of **New Entry** (ADR 0015). Nothing is created until there is text or a picture; then the entry is
/// a note like any other and the editor takes over.
@MainActor
@Observable
public final class NewJournalEntryModel: Identifiable {
    /// The folder of the journal.
    public let journal: String
    /// The day of the entry: today, or an earlier one for a memory.
    public var date: JournalDate
    public var text = ""
    public private(set) var isSaving = false
    public private(set) var error: JournalError?
    /// The note, once it was made.
    public private(set) var path: String?

    @ObservationIgnored private weak var session: VaultSession?
    /// The entry that was made, and the text of the field that is in it.
    @ObservationIgnored private var made: VaultSession.NewJournalEntry?
    @ObservationIgnored private var written = ""

    init(session: VaultSession, journal: String, date: JournalDate) {
        self.session = session
        self.journal = journal
        self.date = date
    }

    public var hasText: Bool { !text.allSatisfy(\.isWhitespace) }

    /// Writes the entry, with what is typed until it is written; also into the note that was made for a picture.
    /// Returns the path of the note; `nil` when there is no text, or when it failed (see ``error``; the text stays
    /// in the field).
    @discardableResult
    public func save() async -> String? {
        guard hasText else { return path }
        guard !isSaving else { return nil }
        return await write()
    }

    /// Makes the entry before a picture is put into it, with or without text: a picture of a protected journal goes
    /// straight into the encrypted note and never waits beside it readable.
    public func makeForPicture() async -> String? {
        // The picture must not get lost without a word.
        guard !isSaving else {
            error = .busy
            return nil
        }
        if let path { return path }
        return await write()
    }

    /// The user left. An entry that was made for a picture and got neither the picture nor a text is removed; one that
    /// changed since stays, and so does one whose text waits in the field. Returns whether something was removed.
    @discardableResult
    public func discardIfEmpty() async -> Bool {
        guard !isSaving, !hasText, written.isEmpty, let made, let session else { return false }
        guard await session.removeUntouchedJournalEntry(made) else { return false }
        self.made = nil
        path = nil
        return true
    }

    private var textToWrite: String { hasText ? text : "" }

    /// Makes the entry, or writes the text into it while its file is as it was made.
    private func write() async -> String? {
        guard let session else { return nil }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            // Again when something was typed meanwhile: the editor that takes over reads the file.
            while made == nil || textToWrite != written {
                let current = textToWrite
                if let made {
                    self.made = try await session.writeJournalEntry(made, text: current)
                } else {
                    made = try await session.createJournalEntry(in: journal, on: date, text: current)
                }
                written = current
                path = made?.path
            }
            return path
        } catch {
            self.error = JournalError(error)
            return nil
        }
    }
}

extension VaultSession {
    /// The field for a new entry of `journal`, for today unless `date` says another day.
    public func newJournalEntry(in journal: String, on date: JournalDate? = nil) -> NewJournalEntryModel? {
        guard let day = date ?? JournalDate(now()) else { return nil }
        return NewJournalEntryModel(session: self, journal: journal, date: day)
    }
}
