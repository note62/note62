import Foundation
import GRDB

/// A note and the time of the last change of its file.
public struct RecentlyEditedNote: Sendable, Hashable, Identifiable {
    /// The path of the file; a locked note has the name of its encrypted file (`Note.md.n62lock`).
    public var path: String
    public var modified: Date
    public var id: String { path }

    public init(path: String, modified: Date) {
        self.path = path
        self.modified = modified
    }
}

extension VaultIndex {
    /// The notes changed last, the newest first, at most `limit` (#1335). A locked note is among them by the time of
    /// its encrypted file. Read from the index alone: no file of the vault is opened.
    public func recentlyEdited(limit: Int) async throws -> [RecentlyEditedNote] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT path, mtime FROM notes
                    UNION ALL SELECT path, mtime FROM attachments WHERE path LIKE '%.md.n62lock'
                    ORDER BY mtime DESC, path LIMIT ?
                    """, arguments: [limit]
            ).map { RecentlyEditedNote(path: $0["path"], modified: Date(timeIntervalSince1970: $0["mtime"])) }
        }
    }
}
