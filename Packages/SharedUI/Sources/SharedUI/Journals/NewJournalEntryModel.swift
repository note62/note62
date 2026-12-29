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
    /// Where it was: written as the property `place` of the entry, nothing when it is empty. A place alone makes no
    /// entry. Whether the journal records places is up to the caller (``JournalSettings/recordPlace``).
    public var place = ""
    public private(set) var isSaving = false
    public private(set) var error: JournalError?
    /// The note, once it was made.
    public private(set) var path: String?

    @ObservationIgnored private weak var session: VaultSession?
    /// The entry that was made, and what of the fields is in it.
    @ObservationIgnored private var made: VaultSession.NewJournalEntry?
    @ObservationIgnored private var written = Fields()

    private struct Fields: Equatable {
        var text = ""
        var place = ""

        /// The text of the note, with the place as a property.
        var note: String {
            guard !place.isEmpty else { return text }
            // Text that only looks like the start of properties stays text, below the properties.
            return FrontmatterEditing.setting(.text(place), for: "place", in: text)
                ?? (["---"] + FrontmatterEditing.yamlLines(key: "place", value: .text(place)) + ["---", text])
                .joined(separator: "\n")
        }
    }

    init(session: VaultSession, journal: String, date: JournalDate) {
        self.session = session
        self.journal = journal
        self.date = date
    }

    public var hasText: Bool { !text.allSatisfy(\.isWhitespace) }

    /// Writes the entry, with what is typed until it is written; also into the note that was made for a picture.
    /// A place without text goes only into a note that was made already. Returns the path of the note; `nil` when there
    /// is no text, or when it failed (see ``error``; the text stays in the field).
    @discardableResult
    public func save() async -> String? {
        // A field that was emptied does not empty the note.
        guard hasText || (made != nil && written.text.isEmpty && fields != written) else { return path }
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

    /// The user left. An entry that was made for a picture and got neither the picture nor a text is removed, also
    /// when it has a place; one that changed since stays, and so does one whose text waits in the field. Returns
    /// whether something was removed.
    @discardableResult
    public func discardIfEmpty() async -> Bool {
        guard !isSaving, !hasText, written.text.isEmpty, let made, let session else { return false }
        guard await session.removeUntouchedJournalEntry(made) else { return false }
        self.made = nil
        path = nil
        return true
    }

    private var fields: Fields {
        Fields(text: hasText ? text : "", place: place.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    /// Makes the entry, or writes the text into it while its file is as it was made.
    private func write() async -> String? {
        guard let session else { return nil }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            // Again when something was typed meanwhile: the editor that takes over reads the file.
            while made == nil || fields != written {
                let current = fields
                if let made {
                    self.made = try await session.writeJournalEntry(made, text: current.note)
                } else {
                    made = try await session.createJournalEntry(in: journal, on: date, text: current.note)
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
