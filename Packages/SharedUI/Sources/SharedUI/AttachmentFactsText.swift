import Foundation

/// The text of the status bar for an open attachment (docs/09): `Image PNG · 1920 × 1080 px · 245 kB · modified
/// 12. 12. 2026 · taken 3. 8. 2026`. The words are in the string catalog of the app (cs, en, with plurals); sizes, dates
/// and numbers follow `locale`, the language of the app, never Czech by default.
public enum AttachmentFactsText {
    /// The parts of the text, in the order they are shown; a part whose fact is unknown is not there.
    /// With `fileOnly` (a file the editor shows: the bar already says its kind and lines) only the size and the dates.
    public static func parts(
        _ facts: AttachmentFacts, locale: Locale = .current, calendar: Calendar = .current,
        timeZone: TimeZone = .current, fileOnly: Bool = false
    ) -> [String] {
        var parts: [String] = fileOnly ? [] : [kind(facts)]
        if !fileOnly, let width = facts.pixelWidth, let height = facts.pixelHeight, width > 0, height > 0 {
            let across = digits(width, locale)
            let down = digits(height, locale)
            parts.append(String(localized: "\(across) × \(down) px"))
        }
        if !fileOnly, let pages = facts.pages {
            parts.append(count(pages, String(localized: "\(pages) pages", locale: plain), locale))
        }
        if !fileOnly, let lines = facts.lines {
            parts.append(count(lines, String(localized: "\(lines) lines", locale: plain), locale))
        }
        if let size = facts.byteCount {
            parts.append(Int64(size).formatted(ByteCountFormatStyle(style: .file, locale: locale)))
        }
        func date(_ date: Date) -> String {
            date.formatted(
                Date.FormatStyle(date: .numeric, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
            )
        }
        if let modified = facts.modified { parts.append(String(localized: "modified \(date(modified))")) }
        if let taken = facts.taken { parts.append(String(localized: "taken \(date(taken))")) }
        return parts
    }

    public static func text(
        _ facts: AttachmentFacts, locale: Locale = .current, calendar: Calendar = .current,
        timeZone: TimeZone = .current, fileOnly: Bool = false
    ) -> String {
        parts(facts, locale: locale, calendar: calendar, timeZone: timeZone, fileOnly: fileOnly).joined(
            separator: " · ")
    }

    /// The label of the button that shows the notes using the attachment.
    public static func usage(count notes: Int, locale: Locale = .current) -> String {
        guard notes > 0 else { return String(localized: "not used in any note") }
        return count(notes, String(localized: "used in \(notes) notes", locale: plain), locale)
    }

    private static func kind(_ facts: AttachmentFacts) -> String {
        switch facts.category {
        case .pdf: String(localized: "PDF")
        case .image: String(localized: "Image \(facts.format)")
        case .text:
            if facts.format == "Text" { String(localized: "Text") } else { facts.format }
        case .other:
            if facts.format.isEmpty { String(localized: "File") } else { String(localized: "File \(facts.format)") }
        }
    }

    /// The number is put into the plural text without separators (the plural form depends on it); ``count`` then writes it
    /// with the separators of the language.
    private static let plain = Locale(identifier: "en_US_POSIX")

    private static func digits(_ value: Int, _ locale: Locale) -> String {
        value.formatted(.number.grouping(.never).locale(locale))
    }

    /// `text` was made with the plain number (so the catalog can choose the plural form); the number in it is written
    /// with the separators of the language.
    private static func count(_ value: Int, _ text: String, _ locale: Locale) -> String {
        let digits = String(value)
        let formatted = value.formatted(.number.locale(locale))
        guard digits != formatted, let range = text.range(of: digits) else { return text }
        return text.replacingCharacters(in: range, with: formatted)
    }
}
