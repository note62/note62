import Foundation
import VaultKit

/// A journal of the vault (ADR 0015): a folder with a mark in `.note62/journals/`.
public struct Journal: Identifiable, Hashable, Sendable {
    /// The folder of the journal.
    public let path: String
    /// Whether the folder is protected by the password of the locked notes (docs/16).
    public let isProtected: Bool

    public var id: String { path }
    /// The name of the journal is the name of its folder.
    public var name: String { VaultPath.name(of: path) }
}

/// An entry as its file name tells it; nothing of the file is read.
public struct JournalEntry: Identifiable, Hashable, Sendable {
    /// The vault path of the note.
    public let path: String
    public let name: JournalEntryName

    public var id: String { path }
    public var date: JournalDate { name.date }
}

/// The journals of a vault.
public struct JournalList: Equatable, Sendable {
    /// By name.
    public var journals: [Journal] = []
    /// A mark cannot be read or understood, so a journal may be missing here (and agents get nothing, ADR 0015).
    public var isDamaged = false
}

/// Why something could not be done with a journal.
public enum JournalError: Error, Equatable, Sendable {
    /// The name is empty or has nothing that can be the name of a folder.
    case invalidName
    /// A file or a folder of the name is there already; an existing folder cannot become a journal.
    case alreadyExists(String)
    /// The folder has another purpose: the archive, the templates or the daily notes.
    case reservedFolder(String)
    /// The folder for new journals is a journal or lies in one; journals cannot be nested.
    case folderInJournal(String)
    /// The journal is gone (renamed, moved or deleted meanwhile).
    case notFound(String)
    /// The journal is being protected or moved to the trash.
    case busy
    /// The journal is protected and closed.
    case locked
    /// The journal is protected and the keys cannot be read here: nothing is written readable instead.
    case keysUnavailable
    /// The entry was changed elsewhere since it was made: the text of the field was not written into it.
    case entryChanged
    case other(String)

    init(_ error: any Error) {
        self = error as? JournalError ?? .other((error as NSError).localizedDescription)
    }
}

extension JournalDate {
    /// The day of `date` in the Gregorian calendar, whatever calendar the device uses.
    public init?(_ date: Date, in timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let number = day.day else { return nil }
        self.init(year: year, month: month, day: number)
    }
}
