import Foundation
import VaultKit

/// The texts about journals that the Mac, the iPhone and the iPad share (ADR 0015).
public enum JournalText {
    public static func message(_ error: JournalError) -> String {
        switch error {
        case .invalidName: String(localized: "The name cannot be used as a file name.")
        case .alreadyExists(let path): String(localized: "“\(path)” exists already. Nothing was replaced.")
        case .reservedFolder(let path):
            String(localized: "“\(path)” is the folder of the archive, the templates or the daily notes.")
        case .folderInJournal(let path):
            String(
                localized: """
                    “\(path)” is a journal or lies in one, so no journal can be created there. \
                    Choose another folder for new journals in Settings › Folders and Roles.
                    """)
        case .notFound(let path): String(localized: "“\(path)” no longer exists.")
        case .busy: String(localized: "The journal is being changed right now. Try again in a moment.")
        case .locked: String(localized: "The journal is locked. Unlock it and try again.")
        case .keysUnavailable:
            String(localized: "The journal is protected and its keys cannot be read, so nothing was written.")
        case .entryChanged:
            String(localized: "The entry was changed elsewhere meanwhile, so the text was not written into it.")
        case .other(let message): message
        }
    }

    public static func message(_ notice: JournalEntryDraft.Notice) -> String {
        switch notice {
        case .failed(let error): message(error)
        case .photoNotStored(let failure):
            String(localized: "The picture could not be added, so the entry was not saved. \(failure.namedMessage)")
        case .photoUnreadable: String(localized: "A picture could not be read, so it was not added.")
        case .photosNotAdded(let failures): failures.map(\.namedMessage).joined(separator: "\n")
        case .placeNotRecorded: String(localized: "This journal does not record places, so nothing was added.")
        case .keptEntryIsLocked:
            String(
                localized: "An unfinished entry of this journal is encrypted. Unlock the notes, then open New Entry.")
        }
    }

    /// The name of a place: the part of the city and the city, each only when it is known.
    public static func place(partOfCity: String?, city: String?) -> String? {
        var parts: [String] = []
        for part in [partOfCity, city].compactMap(\.self) where !part.isEmpty && !parts.contains(part) {
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The name of an entry in a list: its day, with the number of a further entry of that day or with the title that
    /// follows the date in the name of the file.
    public static func title(of entry: JournalEntry, locale: Locale = .current) -> String {
        let day = day(entry.date, locale: locale)
        switch entry.name.number {
        case 1: return day
        case let number?: return "\(day) (\(number))"
        case nil:
            // `2026-12-29 Title.md`, protected `2026-12-29 Title.md.n62lock`.
            let stem = LockedNoteName.stem(entry.name.fileName)
            let title = stem.dropFirst(11).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? day : "\(day) – \(title)"
        }
    }

    /// The day in full, without the year when it is the one of `today`.
    public static func day(_ date: JournalDate, today: JournalDate? = nil, locale: Locale) -> String {
        text(of: date, locale: locale) {
            let day = $0.weekday(.wide).day().month(.wide)
            return date.year == today?.year ? day : day.year()
        }
    }

    /// The day as the title of the page: with a capital letter also where the names of days have none.
    static func heading(_ date: JournalDate, locale: Locale = .current) -> String {
        let day = day(date, locale: locale)
        return day.prefix(1).uppercased(with: locale) + day.dropFirst()
    }

    /// The month under the number of a day in the timeline, with the year when it is not the one of `today`.
    public static func month(_ date: JournalDate, today: JournalDate?, locale: Locale) -> String {
        // Asked for together, Czech writes the month in full, which does not fit there.
        let month = text(of: date, locale: locale) { $0.month(.abbreviated) }
        guard date.year != today?.year else { return month }
        return month + " " + text(of: date, locale: locale) { $0.year() }
    }

    /// The date has no time zone, so none may move it.
    private static func text(
        of date: JournalDate, locale: Locale, _ parts: (Date.FormatStyle) -> Date.FormatStyle
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = locale
        let components = DateComponents(year: date.year, month: date.month, day: date.day)
        guard let moment = calendar.date(from: components) else { return date.description }
        return moment.formatted(
            parts(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)))
    }
}
