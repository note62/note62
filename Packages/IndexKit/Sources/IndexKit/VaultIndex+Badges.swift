import Foundation
import GRDB
import MarkdownKit

/// A badge `[text]{.badge .color}` as one note uses it (docs/03, "Štítek (badge)").
public struct BadgeUse: Sendable, Hashable {
    public var text: String
    /// One of `CalloutVocabulary.colors`; gray when the badge names none.
    public var color: String
    /// The note that has it.
    public var path: String
    /// How many times the note has it.
    public var uses: Int
    public var modified: Date

    public init(text: String, color: String, path: String, uses: Int, modified: Date) {
        self.text = text
        self.color = color
        self.path = path
        self.uses = uses
        self.modified = modified
    }
}

/// A badge read from a note.
struct ParsedBadge: Sendable, Equatable {
    var text: String
    var color: String

    /// The badges of a note, as the editor colors them: not those in code, a comment or the frontmatter.
    static func all(in text: String) -> [ParsedBadge] {
        // Most notes have none: they are not tokenized a second time.
        guard text.contains(".badge") else { return [] }
        let normalized = text.precomposedStringWithCanonicalMapping as NSString
        let tokenizer = MarkdownTokenizer(normalized as String)
        return tokenizer.tokens(in: 0..<normalized.length).compactMap { token in
            guard token.kind == .badge else { return nil }
            return ParsedBadge(source: normalized.substring(with: token.nsRange))
        }
    }

    /// `[text]{attributes}`; `nil` for a badge without a text.
    private init?(source: String) {
        guard source.hasPrefix("["), let split = source.range(of: "]{", options: .backwards) else { return nil }
        let inner = String(source[source.index(after: source.startIndex)..<split.lowerBound])
        guard !inner.allSatisfy(\.isWhitespace), !inner.contains(where: { $0 == "[" || $0 == "]" }) else {
            return nil
        }
        text = inner
        let classes = source[split.upperBound...].dropLast().split(whereSeparator: \.isWhitespace)
        color =
            classes.lazy.compactMap { word in
                CalloutVocabulary.colors.first { word == ".\($0)" }
            }.first ?? "gray"
    }
}

extension IndexWriter {
    static func insertBadges(_ badges: [ParsedBadge], noteID: Int64, db: Database) throws {
        for badge in badges {
            try db.run("INSERT INTO badges(note_id, text, color) VALUES (?,?,?)", [noteID, badge.text, badge.color])
        }
    }
}

extension VaultIndex {
    /// Every badge with the note that uses it, one row for a note, a text and a color. Locked notes and ignored
    /// folders are not in the index; the folders excluded in the settings are left out by the caller.
    public func badgeUses() async throws -> [BadgeUse] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT b.text AS text, b.color AS color, n.path AS path, count(*) AS uses, n.mtime AS mtime
                    FROM badges b JOIN notes n ON n.id = b.note_id GROUP BY b.note_id, b.text, b.color
                    """
            ).map { row in
                BadgeUse(
                    text: row["text"], color: row["color"], path: row["path"], uses: row["uses"],
                    modified: Date(timeIntervalSince1970: row["mtime"]))
            }
        }
    }
}
