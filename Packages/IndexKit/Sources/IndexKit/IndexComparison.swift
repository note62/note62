import Foundation
import GRDB
import VaultKit

/// The notes of the index compared with a fresh walk of the vault (the diagnostics of "the index has more notes
/// than the disk"). It holds paths and reasons only, never the content of a note.
public struct IndexComparison: Sendable, Hashable {
    public enum Side: String, Sendable, Hashable {
        /// A row of the index that the walk did not find.
        case indexOnly
        /// A note of the disk that the index does not have.
        case diskOnly
    }

    public enum Reason: Sendable, Hashable {
        /// Index only: nothing is at the path any more (deleted or moved without the index hearing of it).
        case missing
        /// The other side has the same name in another letter case or Unicode form (the path is its spelling there).
        case otherSpelling(String)
        /// Index only: the path is in an ignored folder or matches an ignore pattern (`.trash`, `.git`, `settings.json`).
        case ignored
        /// Index only: the file or one of its folders is a symbolic link (never followed).
        case symbolicLink
        /// Index only: the path is a folder or a special file.
        case notRegularFile
        /// Index only: the file is there but the walk did not reach it (an unreadable folder, a folder seen twice).
        case notReached
        /// Disk only: a file that was not indexed and has no recorded problem (the index is behind).
        case notIndexed
        /// Disk only: the index skipped the file and recorded why.
        case problem(IndexIssue.Kind)

        /// A stable word for machine output.
        public var code: String {
            switch self {
            case .missing: "missing"
            case .otherSpelling: "otherSpelling"
            case .ignored: "ignored"
            case .symbolicLink: "symbolicLink"
            case .notRegularFile: "notRegularFile"
            case .notReached: "notReached"
            case .notIndexed: "notIndexed"
            case .problem(let kind): "problem:\(kind.rawValue)"
            }
        }

        /// The path of the other spelling, for ``otherSpelling(_:)``.
        public var relatedPath: String? {
            if case .otherSpelling(let path) = self { path } else { nil }
        }
    }

    public struct Entry: Sendable, Hashable {
        public var path: String
        public var side: Side
        public var reason: Reason
    }

    /// Rows in the `notes` table.
    public var indexNotes: Int
    /// Notes found by the walk.
    public var diskNotes: Int
    /// Notes of the index below a folder whose name starts with a dot (`.obsidian`, ...). Such folders are not
    /// ignored (docs/02), so these notes count, although a count made by hand that skips dot folders leaves them out.
    public var indexNotesInHiddenFolders: Int
    /// Every difference, ordered by path.
    public var entries: [Entry]

    public var isConsistent: Bool { entries.isEmpty }
    public var indexOnly: [Entry] { entries.filter { $0.side == .indexOnly } }
    public var diskOnly: [Entry] { entries.filter { $0.side == .diskOnly } }
}

extension VaultIndex {
    /// Compares the notes of the index with a fresh walk of `vault` and says, for every difference, why it is
    /// there. Nothing is changed. Run while the indexer works, it may report what the run is about to fix.
    public func compareNotes(with vault: Vault) async throws -> IndexComparison {
        let tree = try vault.scan()
        let disk = tree.notes.map(\.path)
        let (rows, issueKinds) = try await read { db -> ([String], [String: IndexIssue.Kind]) in
            let rows = try String.fetchAll(db, sql: "SELECT path FROM notes ORDER BY path_key")
            var kinds: [String: IndexIssue.Kind] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT path_key, kind FROM issues ORDER BY path_key, kind") {
                if let kind = IndexIssue.Kind(rawValue: row["kind"]) { kinds[row["path_key"]] = kind }
            }
            return (rows, kinds)
        }
        let diskByKey = Dictionary(disk.map { (Keys.path($0), $0) }, uniquingKeysWith: { first, _ in first })
        let indexByKey = Dictionary(rows.map { (Keys.path($0), $0) }, uniquingKeysWith: { first, _ in first })
        let diskByFold = Dictionary(disk.map { (VaultPath.folded($0), $0) }, uniquingKeysWith: { first, _ in first })
        let indexByFold = Dictionary(rows.map { (VaultPath.folded($0), $0) }, uniquingKeysWith: { first, _ in first })

        var entries: [IndexComparison.Entry] = []
        for path in rows where diskByKey[Keys.path(path)] == nil {
            let reason = Self.reasonMissingOnDisk(path, vault: vault, diskByFold: diskByFold)
            entries.append(IndexComparison.Entry(path: path, side: .indexOnly, reason: reason))
        }
        for path in disk where indexByKey[Keys.path(path)] == nil {
            let reason: IndexComparison.Reason
            if let kind = issueKinds[Keys.path(path)] {
                reason = .problem(kind)
            } else if let other = indexByFold[VaultPath.folded(path)] {
                reason = .otherSpelling(other)
            } else {
                reason = .notIndexed
            }
            entries.append(IndexComparison.Entry(path: path, side: .diskOnly, reason: reason))
        }
        entries.sort { ($0.path, $0.side.rawValue) < ($1.path, $1.side.rawValue) }
        let hidden = rows.filter { VaultPath.components($0).dropLast().contains { $0.hasPrefix(".") } }.count
        return IndexComparison(
            indexNotes: rows.count, diskNotes: disk.count, indexNotesInHiddenFolders: hidden, entries: entries)
    }

    /// Why a row of the index has no note in the walk.
    private static func reasonMissingOnDisk(
        _ path: String, vault: Vault, diskByFold: [String: String]
    ) -> IndexComparison.Reason {
        if let other = diskByFold[VaultPath.folded(path)] { return .otherSpelling(other) }
        if vault.isExcluded(path, isDirectory: false) { return .ignored }
        let url: URL
        do {
            url = try vault.url(for: path)
        } catch VaultError.symbolicLink {
            return .symbolicLink
        } catch VaultError.invalidPath {
            return .ignored
        } catch {
            return .notReached
        }
        do {
            let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            switch type {
            case .typeRegular: return .notReached
            case .typeSymbolicLink: return .symbolicLink
            default: return .notRegularFile
            }
        } catch {
            let code = (error as NSError).code
            let gone = code == NSFileNoSuchFileError || code == NSFileReadNoSuchFileError || code == Int(ENOENT)
            return gone ? .missing : .notReached
        }
    }
}
