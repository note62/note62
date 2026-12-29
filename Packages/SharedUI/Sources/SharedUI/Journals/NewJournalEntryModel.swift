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
    /// The entry that was made without text, for a picture.
    @ObservationIgnored private var madeEmpty: VaultSession.NewJournalEntry?

    init(session: VaultSession, journal: String, date: JournalDate) {
        self.session = session
        self.journal = journal
        self.date = date
    }

    public var hasText: Bool { !text.allSatisfy(\.isWhitespace) }

    /// Writes the entry, also into the note that was made for a picture. Returns the path of the note; `nil` when
    /// there is no text, or when it failed (see ``error``; the text stays in the field).
    @discardableResult
    public func save() async -> String? {
        guard hasText else { return path }
        guard let entry = madeEmpty else { return await make() }
        guard !isSaving, let session else { return nil }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            _ = try await session.writeJournalEntry(entry, text: text)
            madeEmpty = nil
            return entry.path
        } catch {
            self.error = JournalError(error)
            return nil
        }
    }

    /// Makes the entry before a picture is put into it, with or without text: a picture of a protected journal goes
    /// straight into the encrypted note and never waits beside it readable.
    public func makeForPicture() async -> String? {
        // The picture must not get lost without a word.
        guard !isSaving else {
            error = .busy
            return nil
        }
        return await make()
    }

    /// The user left. An entry that was made for a picture and got neither the picture nor a text is removed; one that
    /// changed since stays, and so does one whose text waits in the field. Returns whether something was removed.
    @discardableResult
    public func discardIfEmpty() async -> Bool {
        guard !isSaving, !hasText, let entry = madeEmpty, let session else { return false }
        guard await session.removeUntouchedJournalEntry(entry) else { return false }
        madeEmpty = nil
        path = nil
        return true
    }

    private func make() async -> String? {
        if let path { return path }
        guard !isSaving, let session else { return nil }
        isSaving = true
        defer { isSaving = false }
        error = nil
        let isEmpty = !hasText
        do {
            let entry = try await session.createJournalEntry(in: journal, on: date, text: isEmpty ? "" : text)
            if isEmpty { madeEmpty = entry }
            path = entry.path
        } catch {
            self.error = JournalError(error)
        }
        return path
    }
}

extension VaultSession {
    /// The field for a new entry of `journal`, for today unless `date` says another day.
    public func newJournalEntry(in journal: String, on date: JournalDate? = nil) -> NewJournalEntryModel? {
        guard let day = date ?? JournalDate(now()) else { return nil }
        return NewJournalEntryModel(session: self, journal: journal, date: day)
    }
}
