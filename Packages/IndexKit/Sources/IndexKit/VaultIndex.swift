import Foundation
import GRDB
import VaultKit

/// The SQLite index of one vault: notes, headings, links, tags, tasks, attachments and full text search
/// (docs/01, "Index").
///
/// The index is a cache. It lives outside the vault (`Application Support/Note62/<vaultID>/index/`, see
/// ``defaultDirectory(for:)``) and is rebuilt from the files whenever it is damaged, written by a build with
/// another schema or by another vault. A `VaultIndex` is for **reading** (search, links, tags, tasks); the
/// files are read and the database written by a ``VaultIndexer``, one per vault and process.
///
/// SQLite runs in WAL mode: one writer and any number of readers that never block each other. Every read
/// method sees one consistent snapshot (a read transaction), also while the indexer commits.
///
/// ```swift
/// let vault = try Vault.open(at: folder)
/// let index = try VaultIndex.open(vault: vault)
/// let indexer = VaultIndexer(vault: vault, index: index)
/// try await indexer.sync()
/// let hits = try await index.search("ukol")
/// ```
public final class VaultIndex: Sendable {
    public enum OpenMode: Sendable, Equatable {
        /// Creates, migrates and, when needed, rebuilds the database.
        case readWrite
        /// For processes that only read (a Share extension, a widget): never changes the database and throws
        /// ``IndexError/unavailable(_:)`` when it is missing or cannot be used.
        case readOnly
    }

    let pool: DatabasePool
    /// The vault the index belongs to.
    public let vaultID: UUID
    /// The database file.
    public let databaseURL: URL
    /// True when ``open(vault:directory:mode:)`` found a database it could not use and created a new one.
    public let wasRebuilt: Bool
    /// Why the database was rebuilt (for the log).
    public let rebuildReason: String?

    /// Device and inode of the database file when it was opened (nil when it could not be read).
    private let fileIdentity: FileIdentity?
    private let closedFlag = ClosedFlag()

    /// The folder with the role Archive, read whenever a task overview is built, so that a change of the role shows
    /// at once (docs/07, "Archiv a koš"). `nil` when the vault has none.
    var archiveFolder: String? { archiveRoles.folder() }
    /// The folders with the role "Tasks only in notes", read the same way (docs/07, "Lokální úkoly").
    var localTaskFolders: [String] { archiveRoles.localTaskFolders() }
    /// The folder of the templates: what is written in a template is no task yet (docs/03).
    var templatesFolder: TemplatesFolder? { archiveRoles.templatesFolder() }
    /// The folders of the journals: the tasks of their entries stay in the entries (ADR 0015).
    var journalFolders: [String] { archiveRoles.journalFolders() }
    let archiveRoles: ArchiveRoleSource

    init(
        pool: DatabasePool, vaultID: UUID, databaseURL: URL, rebuildReason: String?,
        archiveRoles: ArchiveRoleSource = ArchiveRoleSource()
    ) {
        self.archiveRoles = archiveRoles
        self.pool = pool
        self.fileIdentity = FileIdentity(path: databaseURL.path)
        self.vaultID = vaultID
        self.databaseURL = databaseURL
        self.wasRebuilt = rebuildReason != nil
        self.rebuildReason = rebuildReason
    }

    static let databaseFileName = "index.sqlite"

    /// `Application Support/Note62/<vaultID>/index/`. Only the files of the index are in it; the version history
    /// (`../history/`) is never touched by rebuilding.
    public static func defaultDirectory(for vaultID: UUID) throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return VaultSupportFolder.root(applicationSupport: base, vaultID: vaultID)
            .appendingPathComponent("index", isDirectory: true)
    }

    /// Opens the index of `vault`.
    ///
    /// - Parameter directory: where the database lives; it must be dedicated to the index (a rebuild deletes
    ///   `index.sqlite` and its `-wal` and `-shm` files there, nothing else). Defaults to
    ///   ``defaultDirectory(for:)``.
    /// - Throws: ``IndexError/missingCapability(_:)`` when this SQLite cannot do FTS5 with the
    ///   `unicode61 remove_diacritics 2` tokenizer; ``IndexError/database(_:)`` for other failures (a full disk,
    ///   no permission). A damaged or incompatible database is not an error in the read-write mode: it is
    ///   deleted and created again (``wasRebuilt``).
    public static func open(vault: Vault, directory: URL? = nil, mode: OpenMode = .readWrite) throws -> VaultIndex {
        try checkCapabilities()
        let archive = ArchiveRoleSource(vault)
        let folder = try directory ?? defaultDirectory(for: vault.id)
        let file = folder.appendingPathComponent(databaseFileName)
        guard mode == .readWrite else { return try openReadOnly(vault: vault, file: file, archive: archive) }
        // One instance per database file in the process: a second `open` that found the file unusable would delete
        // it under the first one (which then reads a file that is gone). Opens are serialised for the same reason.
        return try openIndexes.withLock { shared in
            let key = file.resolvingSymlinksInPath().standardizedFileURL.path
            if let live = shared[key]?.index, !live.isReplacedOnDisk, !live.closedFlag.isSet {
                // The database of another vault is never handed out (the files would mix); the owner keeps it.
                guard live.vaultID == vault.id else {
                    throw IndexError.database("\(file.path) is the index of another open vault")
                }
                // The roles each window follows are its own: the index reads from the latest opener that lives.
                live.archiveRoles.adopt(vault)
                return live
            }
            let opened = try openReadWrite(vault: vault, folder: folder, file: file, archive: archive)
            shared[key] = WeakIndex(index: opened)
            return opened
        }
    }

    private static func openReadOnly(
        vault: Vault, file: URL, archive: ArchiveRoleSource
    ) throws -> VaultIndex {
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw IndexError.unavailable("the index does not exist yet")
        }
        do {
            let pool = try attempt(file: file, vaultID: vault.id, mode: .readOnly)
            return VaultIndex(
                pool: pool, vaultID: vault.id, databaseURL: file, rebuildReason: nil, archiveRoles: archive)
        } catch let error as IndexError {
            throw error
        } catch {
            throw IndexError.unavailable("\(error)")
        }
    }

    private static func openReadWrite(
        vault: Vault, folder: URL, file: URL, archive: ArchiveRoleSource
    ) throws -> VaultIndex {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw IndexError.database("cannot create \(folder.path): \(error.localizedDescription)")
        }
        do {
            let pool = try attempt(file: file, vaultID: vault.id, mode: .readWrite)
            return VaultIndex(
                pool: pool, vaultID: vault.id, databaseURL: file, rebuildReason: nil, archiveRoles: archive)
        } catch {
            guard isDamage(error) else { throw map(error) }
            let reason = "\(error)"
            deleteDatabase(at: file)
            do {
                let pool = try attempt(file: file, vaultID: vault.id, mode: .readWrite)
                return VaultIndex(
                    pool: pool, vaultID: vault.id, databaseURL: file, rebuildReason: reason, archiveRoles: archive)
            } catch {
                throw map(error)
            }
        }
    }

    /// True when the database file is gone or is another file than the one this index opened (it was deleted and
    /// created again, by another process or a rebuild): the connections of this instance then work on a file nobody
    /// else sees, or fail (`SQLITE_READONLY_DBMOVED`). Close it and ``open(vault:directory:mode:)`` again.
    public var isReplacedOnDisk: Bool {
        guard let fileIdentity else { return false }
        return FileIdentity(path: databaseURL.path) != fileIdentity
    }

    /// Closes the connections. Reads and writes after it fail.
    public func close() throws {
        closedFlag.set()
        do { try pool.close() } catch { throw Self.map(error) }
    }

    /// Deletes every row (notes, links, tasks, identities, ...) in one transaction, keeping the schema. The next
    /// ``VaultIndexer/sync(deep:)`` indexes everything again, all identities are new. This is "Rebuild index" in
    /// the diagnostics.
    public func erase() async throws {
        try await write { db in
            for table in [
                "chunk_vectors", "chunk_failures", "chunks", "attachment_fts", "attachment_text",
                "links", "tags", "headings", "aliases", "tasks", "notes_fts", "notes", "attachments", "issues",
                "orphan_tasks", "pending_tasks", "pending_hints", "removed_notes",
            ] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
    }

    // MARK: Opening

    private struct Incompatible: Error, CustomStringConvertible {
        var description: String
    }

    private static func attempt(file: URL, vaultID: UUID, mode: OpenMode) throws -> DatabasePool {
        var configuration = Configuration()
        configuration.label = "Note62.index"
        configuration.busyMode = .timeout(10)
        configuration.readonly = mode == .readOnly
        configuration.prepareDatabase { db in
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA synchronous = NORMAL")
                // Deleted rows are overwritten with zeros: the text of a note that was locked (docs/16) must not
                // stay readable in the free pages of the database file.
                try db.execute(sql: "PRAGMA secure_delete = ON")
            }
        }
        let pool = try DatabasePool(path: file.path, configuration: configuration)
        do {
            try verify(pool, vaultID: vaultID, mode: mode)
            return pool
        } catch {
            try? pool.close()
            throw error
        }
    }

    private static func verify(_ pool: DatabasePool, vaultID: UUID, mode: OpenMode) throws {
        let check = try pool.read { db in try String.fetchOne(db, sql: "PRAGMA quick_check(1)") }
        guard check == "ok" else { throw Incompatible(description: "integrity check failed: \(check ?? "?")") }
        let migrator = Schema.migrator()
        let ready: Bool = try pool.read { db in
            if try migrator.hasBeenSuperseded(db) { throw Incompatible(description: "schema of a newer build") }
            return try migrator.hasCompletedMigrations(db)
        }
        if !ready {
            guard mode == .readWrite else { throw IndexError.unavailable("the schema is out of date") }
            try migrator.migrate(pool)
        }
        let meta: [String: String] = try pool.read { db in
            var result: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT key, value FROM meta") { result[row["key"]] = row["value"] }
            return result
        }
        if meta.isEmpty {
            guard mode == .readWrite else { throw IndexError.unavailable("the index is empty") }
            try pool.write { db in
                for (key, value) in [
                    "format": Schema.formatName, "contentVersion": String(Schema.contentVersion),
                    "vaultID": vaultID.uuidString,
                ] {
                    try db.execute(sql: "INSERT INTO meta(key, value) VALUES (?, ?)", arguments: [key, value])
                }
            }
            return
        }
        guard meta["format"] == Schema.formatName else { throw Incompatible(description: "not an index") }
        guard meta["contentVersion"] == String(Schema.contentVersion) else {
            throw Incompatible(description: "content version \(meta["contentVersion"] ?? "?")")
        }
        guard meta["vaultID"] == vaultID.uuidString else { throw Incompatible(description: "another vault") }
    }

    /// Whether the failure means "this file is no good" (as opposed to a full disk or a missing permission).
    /// A generic `SQLITE_ERROR` or a transient `SQLITE_SCHEMA` (another connection changed the schema meanwhile) is
    /// not damage: deleting the file for it would take it from under every other connection.
    private static func isDamage(_ error: Error) -> Bool {
        if error is Incompatible { return true }
        guard let error = error as? DatabaseError else { return false }
        switch error.resultCode.primaryResultCode {
        case .SQLITE_CORRUPT, .SQLITE_NOTADB, .SQLITE_MISMATCH, .SQLITE_FORMAT:
            return true
        default:
            return false
        }
    }

    private static func deleteDatabase(at file: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: file.path + suffix)
        }
    }

    static func map(_ error: Error) -> IndexError {
        if let error = error as? IndexError { return error }
        if let error = error as? DatabaseError {
            switch error.resultCode.primaryResultCode {
            case .SQLITE_CORRUPT, .SQLITE_NOTADB: return .corrupted(error.description)
            default: return .database(error.description)
            }
        }
        return .database("\(error)")
    }

    // MARK: SQLite capabilities

    /// FTS5 with the `unicode61 remove_diacritics 2` tokenizer is a must (ADR 0005); the system SQLite of old
    /// Linux distributions may lack it. Checked once per process against an in-memory database.
    private static let capabilityCheck: Result<Void, IndexError> = {
        do {
            let queue = try DatabaseQueue()
            try queue.write { db in
                try db.execute(
                    sql: "CREATE VIRTUAL TABLE probe USING fts5(x, tokenize = 'unicode61 remove_diacritics 2')")
                try db.execute(sql: "INSERT INTO probe(x) VALUES ('úkol')")
                let found = try Int.fetchOne(db, sql: "SELECT count(*) FROM probe WHERE probe MATCH 'ukol'") ?? 0
                guard found == 1 else { throw IndexError.missingCapability("remove_diacritics 2 does not work") }
            }
            return .success(())
        } catch let error as IndexError {
            return .failure(error)
        } catch {
            return .failure(.missingCapability("FTS5 is not available: \(error)"))
        }
    }()

    static func checkCapabilities() throws {
        try capabilityCheck.get()
    }

    /// Makes the text of notes that were removed (locked, docs/16) disappear from the files of the index. Rows
    /// deleted before are zeroed in the file (`secure_delete`), but the words of the full text index stay in its
    /// segments (a removal only marks them) until they are merged, and earlier versions of the pages stay in the
    /// write-ahead log: the segments are merged (`optimize`) and the log is written into the database file and
    /// emptied.
    public func scrub() async throws {
        do {
            try await pool.barrierWriteWithoutTransaction { db in
                try db.execute(sql: "INSERT INTO notes_fts(notes_fts) VALUES('optimize')")
                try db.execute(sql: "INSERT INTO attachment_fts(attachment_fts) VALUES('optimize')")
                try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            }
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: Database access

    func read<T: Sendable>(_ body: @Sendable @escaping (Database) throws -> T) async throws -> T {
        // A read that meets a busy or locked database (a checkpoint, another process, a long write) after the busy
        // timeout is tried again a few times: the work of the indexer must not make a search fail.
        var attempt = 0
        while true {
            do {
                return try await pool.read(body)
            } catch let error as DatabaseError where Self.isBusy(error) && attempt < 3 {
                attempt += 1
                try await Task.sleep(for: .milliseconds(200 * attempt))
            } catch {
                throw Self.map(error)
            }
        }
    }

    static func isBusy(_ error: DatabaseError) -> Bool {
        switch error.resultCode.primaryResultCode {
        case .SQLITE_BUSY, .SQLITE_LOCKED: true
        default: false
        }
    }

    func write<T: Sendable>(_ body: @Sendable @escaping (Database) throws -> T) async throws -> T {
        do {
            return try await pool.write(body)
        } catch {
            throw Self.map(error)
        }
    }
}

extension Database {
    /// Executes a statement through the statement cache (compiled once per connection).
    func run(_ sql: String, _ arguments: StatementArguments = StatementArguments()) throws {
        try cachedStatement(sql: sql).execute(arguments: arguments)
    }
}

/// Device and inode of a file.
struct FileIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = UInt64(info.st_dev)
        inode = UInt64(info.st_ino)
    }
}

struct WeakIndex {
    weak var index: VaultIndex?
}

/// The indexes that are open in this process, by database file (see ``VaultIndex/open(vault:directory:mode:)``).
final class OpenIndexes: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var indexes: [String: WeakIndex] = [:]

    func withLock<T>(_ body: (inout [String: WeakIndex]) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        indexes = indexes.filter { $0.value.index != nil }
        return try body(&indexes)
    }
}

let openIndexes = OpenIndexes()

final class ClosedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
