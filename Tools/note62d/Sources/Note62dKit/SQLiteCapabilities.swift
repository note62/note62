import Foundation
import GRDB

/// A SQLite version, `3.55.0`.
public struct SQLiteVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `3.45.1` (also `3.45`, and `3.45.1.2` of a patched build: the fourth number is ignored).
    public init?(parsing text: String) {
        let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count >= 2, numbers.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        self.init(numbers[0]!, numbers[1]!, numbers.count > 2 ? numbers[2]! : 0)
    }

    public static func < (lhs: SQLiteVersion, rhs: SQLiteVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

/// What the SQLite that `note62d` runs on lacks. The text says what to do about it.
public struct SQLiteCapabilityError: Error, Equatable, CustomStringConvertible, Sendable {
    public var message: String
    public var description: String { message }
}

/// The SQLite behind GRDB, checked at start (docs/11, "SQLite v note62d"): a recent enough version, FTS5 and the
/// `unicode61 remove_diacritics 2` tokenizer the search index is built on. The Docker image links its own SQLite, so
/// the check passes there by construction; it protects a build against the system SQLite (a distribution package, a
/// developer's Mac) and shows which SQLite is in use.
public struct SQLiteCapabilities: Equatable, Sendable, CustomStringConvertible {
    /// `remove_diacritics 2` needs 3.27; this leaves room for what the index uses besides.
    public static let minimumVersion = SQLiteVersion(3, 38, 0)

    public static let tokenizer = "unicode61 remove_diacritics 2"

    public var version: String
    public var sourceID: String

    public var description: String { "SQLite \(version) (\(sourceID))" }

    /// Checks the SQLite of this process against an in-memory database.
    public static func check(
        minimum: SQLiteVersion = minimumVersion, tokenizer: String = tokenizer
    ) throws -> SQLiteCapabilities {
        let queue = try DatabaseQueue()
        return try queue.write { db in try check(in: db, minimum: minimum, tokenizer: tokenizer) }
    }

    static func check(in db: Database, minimum: SQLiteVersion, tokenizer: String) throws -> SQLiteCapabilities {
        let versionText = try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? ""
        let sourceID = try String.fetchOne(db, sql: "SELECT sqlite_source_id()") ?? "unknown source"
        let hint = "Use the Docker image of note62d (it bundles SQLite) or a SQLite built with SQLITE_ENABLE_FTS5."
        guard let version = SQLiteVersion(parsing: versionText) else {
            throw SQLiteCapabilityError(message: "Cannot read the SQLite version (\"\(versionText)\"). \(hint)")
        }
        guard version >= minimum else {
            throw SQLiteCapabilityError(
                message: "SQLite \(version) is too old: note62d needs \(minimum) or newer. \(hint)")
        }
        do {
            try db.execute(sql: "CREATE VIRTUAL TABLE temp.capability_probe USING fts5(x, tokenize = '\(tokenizer)')")
        } catch {
            throw SQLiteCapabilityError(
                message: "SQLite \(version) has no FTS5 or no '\(tokenizer)' tokenizer (\(error)). "
                    + "The search index needs both. \(hint)")
        }
        // The tokenizer must fold diacritics (remove_diacritics 2), not only exist: Czech text is searched without them.
        try db.execute(sql: "INSERT INTO capability_probe(x) VALUES ('úkol'), ('Čeština')")
        for (word, expected) in [("ukol", 1), ("cestina", 1), ("UKOL", 1), ("kolo", 0)] {
            let found =
                try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM capability_probe WHERE capability_probe MATCH ?",
                    arguments: [word]) ?? -1
            guard found == expected else {
                let what = "\"\(word)\" matched \(found) rows, expected \(expected)"
                throw SQLiteCapabilityError(
                    message: "The tokenizer '\(tokenizer)' of SQLite \(version) does not fold diacritics and case "
                        + "as the search index expects (\(what)). \(hint)")
            }
        }
        try db.execute(sql: "DROP TABLE temp.capability_probe")
        return SQLiteCapabilities(version: version.description, sourceID: sourceID)
    }
}
