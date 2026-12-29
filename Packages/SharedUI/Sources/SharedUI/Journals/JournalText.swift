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

    /// The day in full. The date has no time zone, so none may move it.
    static func day(_ date: JournalDate, locale: Locale = .current) -> String {
        format(date, Date.FormatStyle(date: .complete, time: .omitted, locale: locale))
    }

    /// The day as the title of the page: with a capital letter also where the names of days have none.
    static func heading(_ date: JournalDate, locale: Locale = .current) -> String {
        let day = day(date, locale: locale)
        return day.prefix(1).uppercased(with: locale) + day.dropFirst()
    }

    /// The short name of the month for the column of the days.
    static func month(_ date: JournalDate, locale: Locale = .current) -> String {
        format(date, Date.FormatStyle(locale: locale).month(.abbreviated))
    }

    private static func format(_ date: JournalDate, _ style: Date.FormatStyle) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = style.locale
        let components = DateComponents(year: date.year, month: date.month, day: date.day)
        guard let moment = calendar.date(from: components) else { return date.description }
        var style = style
        style.calendar = calendar
        style.timeZone = .gmt
        return moment.formatted(style)
    }
}
