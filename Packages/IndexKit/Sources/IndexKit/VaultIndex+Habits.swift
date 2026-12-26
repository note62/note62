import Foundation
import GRDB

extension VaultIndex {
    /// The notes with the frontmatter key `habit` (#1052), by path. The excluded folders, the archive and the other
    /// notes the task overviews leave out (``overviewConditions(folder:notes:)``) are left out here too. A locked
    /// note has no frontmatter in the index, so it is never among them.
    public func habitPaths() async throws -> [String] {
        let (conditions, arguments) = overviewConditions()
        let sql = """
            SELECT n.path FROM notes n
            WHERE json_type(n.frontmatter, '$.habit') IS NOT NULL AND \(conditions.joined(separator: " AND "))
            ORDER BY n.path_key
            """
        return try await read { db in try String.fetchAll(db, sql: sql, arguments: arguments) }
    }
}
