import Foundation
import MarkdownKit
import VaultKit

/// The heading of an entry in the PDF of a journal: its date and the recorded place. A new entry has the date only in
/// the name of its file and the place only among its properties, which a document does not show.
enum JournalEntryHeading {
    /// `false` leaves the entries as they are written.
    static let isShown = true

    /// The Markdown `text` of the entry `name` with the heading before its first line.
    static func added(to text: String, of name: JournalEntryName, locale: Locale = .current) -> String {
        guard isShown else { return text }
        let frontmatter = MarkdownDocument(text).frontmatter
        var heading = JournalText.day(name.date, locale: locale)
        let place = place(frontmatter)
        if !place.isEmpty { heading += " – " + escaped(place) }
        // The properties stay the first thing of the text.
        let end = String.Index(utf16Offset: frontmatter?.location.range.upperBound ?? 0, in: text)
        return "\(text[..<end])\n# \(heading)\n\n\(text[end...])"
    }

    /// The recorded place on one line; empty when there is none.
    static func place(_ frontmatter: Frontmatter?) -> String {
        (frontmatter?["place"]?.scalarText ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A place is a plain text, whatever marks of Markdown it holds.
    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if character.isASCII, character.isPunctuation || character.isSymbol { result.append("\\") }
            result.append(character)
        }
    }
}
