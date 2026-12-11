import Foundation
import GRDB
import VaultKit

/// The records of the index in the regions that are compared with the disk.
extension VaultIndexer {
    static func snapshot(_ db: Database, regions: [Region]) throws -> Snapshot {
        var snapshot = Snapshot()
        for region in regions {
            let (condition, arguments) = region.sqlCondition(column: "path_key")
            snapshot.notes += try Row.fetchAll(
                db, sql: "SELECT id, path, path_key, mtime, size, hash, path_fold FROM notes WHERE \(condition)",
                arguments: arguments
            ).map {
                NoteRecord(
                    rowID: $0["id"], path: $0["path"], pathKey: $0["path_key"], mtime: $0["mtime"], size: $0["size"],
                    hash: $0["hash"], fold: $0["path_fold"])
            }
            snapshot.attachments += try Row.fetchAll(
                db, sql: "SELECT path, path_key, mtime, size, path_fold FROM attachments WHERE \(condition)",
                arguments: arguments
            ).map {
                AttachmentRecord(
                    path: $0["path"], pathKey: $0["path_key"], mtime: $0["mtime"], size: $0["size"],
                    fold: $0["path_fold"])
            }
            try addCaseVariants(of: region, db: db, to: &snapshot)
            snapshot.issues += try Row.fetchAll(
                db,
                sql: "SELECT path_key, kind, mtime, size FROM issues WHERE mtime IS NOT NULL AND \(condition)",
                arguments: arguments
            ).map { IssueRecord(pathKey: $0["path_key"], kind: $0["kind"], mtime: $0["mtime"], size: $0["size"]) }
        }
        return snapshot
    }

    /// The records of the same path (and below it) in other letter case: after `a.md` is renamed to `A.md` the index
    /// still has `a.md`, which must be found even when only the new name is reported.
    static func addCaseVariants(of region: Region, db: Database, to snapshot: inout Snapshot) throws {
        guard !region.isRoot else { return }
        let folded = VaultPath.folded(region.path)
        let noteKeys = Set(snapshot.notes.map(\.pathKey))
        let attachmentKeys = Set(snapshot.attachments.map(\.pathKey))
        let range = "path_fold >= ? AND path_fold < ?"
        let notes = try Row.fetchAll(
            db,
            sql: """
                SELECT id, path, path_key, mtime, size, hash, path_fold FROM notes
                WHERE path_fold = ? OR (\(range))
                """, arguments: [Keys.fold(path: region.path), folded + "/", folded + "0"])
        for row in notes where !noteKeys.contains(row["path_key"] as String) {
            snapshot.notes.append(
                NoteRecord(
                    rowID: row["id"], path: row["path"], pathKey: row["path_key"], mtime: row["mtime"],
                    size: row["size"], hash: row["hash"], fold: row["path_fold"], foldOnly: true))
        }
        let attachments = try Row.fetchAll(
            db,
            sql: "SELECT path, path_key, mtime, size, path_fold FROM attachments WHERE path_fold = ? OR (\(range))",
            arguments: [folded, folded + "/", folded + "0"])
        for row in attachments where !attachmentKeys.contains(row["path_key"] as String) {
            snapshot.attachments.append(
                AttachmentRecord(
                    path: row["path"], pathKey: row["path_key"], mtime: row["mtime"], size: row["size"],
                    fold: row["path_fold"], foldOnly: true))
        }
    }
}
