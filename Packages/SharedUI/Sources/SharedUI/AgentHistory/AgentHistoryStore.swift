import Foundation
import LockKit
import VaultKit

#if canImport(Darwin)
import Darwin
#endif

/// The files of the saved conversations of one vault on this device (docs/08, "Historie konverzací").
///
/// - Where: `Application Support/Note62/<vaultID>/agent-history.noindex/`, outside the vault, so it is not
///   synchronized. The suffix `.noindex` keeps Spotlight out, and the folder is excluded from backups (a backup would
///   keep the text of a conversation that was encrypted later).
/// - One file per conversation: `<id>.json`, or `<id>.json.n62lock` when the conversation holds the text of a note that
///   was protected with a password (the container of docs/16, encrypted with the public key of the vault).
/// - Every write is atomic (a temporary file in the folder, `fsync`, `rename`), the files are readable by the user only.
/// - A damaged or unknown file never breaks the list: it is skipped.
/// - A plain file that was replaced by an encrypted one is overwritten with zeros before it is removed. A file system
///   with snapshots or copy-on-write (APFS) may keep older blocks; the history cannot reach them.
struct AgentHistoryStore: Sendable {
    let directory: URL

    static let plainSuffix = ".json"
    static let lockedSuffix = ".json.n62lock"
    /// Files larger than this are not read (a damaged or hostile file).
    static let maximumFileBytes = 32 * 1_048_576
    /// A conversation larger than this loses its oldest entries when it is saved.
    static let maximumRecordBytes = 8 * 1_048_576

    /// `<Application Support>/Note62/<vaultID>/agent-history.noindex`.
    static func directory(vault: UUID, applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent("Note62", isDirectory: true)
            .appendingPathComponent(vault.uuidString, isDirectory: true)
            .appendingPathComponent("agent-history.noindex", isDirectory: true)
    }

    /// What a file of the history is.
    enum Item: Sendable {
        /// A plain conversation; the header is `nil` when the file cannot be read (damaged, or a newer version).
        case plain(id: UUID, header: ConversationRecord.Header?, modified: Date)
        case locked(id: UUID, modified: Date)
    }

    enum StoreError: Error, Equatable {
        case unreadable
        case encryptionFailed
        case io(String)
    }

    // MARK: Folder

    /// Makes the folder (readable by the user only, out of the backups).
    func prepare() throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(values)
    }

    private func plainURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + Self.plainSuffix) }
    private func lockedURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + Self.lockedSuffix) }

    // MARK: Listing

    /// The conversations in the folder. A plain file next to an encrypted one of the same conversation is what a sealing
    /// that was interrupted left: it is removed.
    func list() -> [Item] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return [] }
        var plain: [UUID: URL] = [:]
        var locked: [UUID: URL] = [:]
        for name in names where !name.hasPrefix(".") {
            if name.hasSuffix(Self.lockedSuffix),
                let id = UUID(uuidString: String(name.dropLast(Self.lockedSuffix.count)))
            {
                locked[id] = directory.appendingPathComponent(name)
            } else if name.hasSuffix(Self.plainSuffix),
                let id = UUID(uuidString: String(name.dropLast(Self.plainSuffix.count)))
            {
                plain[id] = directory.appendingPathComponent(name)
            }
        }
        removeStrayTemporaryFiles(names)
        var items: [Item] = []
        for (id, url) in locked { items.append(.locked(id: id, modified: Self.modified(url))) }
        for (id, url) in plain {
            if locked[id] != nil {
                Self.shred(url)
                continue
            }
            items.append(.plain(id: id, header: Self.header(at: url), modified: Self.modified(url)))
        }
        return items
    }

    /// Temporary files of writes that never finished (older than an hour: another window may be writing now).
    private func removeStrayTemporaryFiles(_ names: [String]) {
        for name in names where name.hasPrefix(".") && name.hasSuffix(".tmp") {
            let url = directory.appendingPathComponent(name)
            if Date().timeIntervalSince(Self.modified(url)) > 3_600 { Self.shred(url) }
        }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func header(at url: URL) -> ConversationRecord.Header? {
        guard let data = readBounded(url),
            let header = try? ConversationRecord.makeDecoder().decode(ConversationRecord.Header.self, from: data),
            header.version == ConversationRecord.currentVersion
        else { return nil }
        return header
    }

    private static func readBounded(_ url: URL) -> Data? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maximumFileBytes, let data = try? Data(contentsOf: url) else { return nil }
        return data
    }

    // MARK: Reading

    func readPlain(_ id: UUID) throws -> ConversationRecord {
        guard let data = Self.readBounded(plainURL(id)),
            let record = try? ConversationRecord.makeDecoder().decode(ConversationRecord.self, from: data),
            record.version == ConversationRecord.currentVersion, record.id == id
        else { throw StoreError.unreadable }
        return record
    }

    /// The container of an encrypted conversation (`N62LOCK`), to be opened with the session of the lock.
    func readLocked(_ id: UUID) throws -> Data {
        guard let data = Self.readBounded(lockedURL(id)), LockedFile.looksLocked(data) else {
            throw StoreError.unreadable
        }
        return data
    }

    /// The conversation inside an encrypted file.
    static func record(from decrypted: Data, id: UUID) throws -> ConversationRecord {
        guard let record = try? ConversationRecord.makeDecoder().decode(ConversationRecord.self, from: decrypted),
            record.version == ConversationRecord.currentVersion, record.id == id
        else { throw StoreError.unreadable }
        return record
    }

    // MARK: Writing

    /// The bytes of a conversation; the oldest entries go when it is too large.
    static func encode(_ record: ConversationRecord) throws -> Data {
        var record = record
        let encoder = ConversationRecord.makeEncoder()
        var data = try encoder.encode(record)
        while data.count > maximumRecordBytes, record.entries.count > 2 {
            record.entries.removeFirst(max(1, record.entries.count / 5))
            data = try encoder.encode(record)
        }
        return data
    }

    func writePlain(_ record: ConversationRecord) throws {
        try prepare()
        try Self.atomicWrite(try Self.encode(record), to: plainURL(record.id), in: directory)
    }

    /// Writes the conversation encrypted with the public key of the lock and removes the plain file of it. The plain
    /// text is never written again for a conversation that is encrypted.
    func writeLocked(_ record: ConversationRecord, key: LockPublicKey) throws {
        try writeLocked(try Self.encode(record), id: record.id, key: key)
    }

    private func writeLocked(_ plain: Data, id: UUID, key: LockPublicKey) throws {
        try prepare()
        let sealed: Data
        do { sealed = try LockedFile.encrypt(plain, to: key) } catch { throw StoreError.encryptionFailed }
        try Self.atomicWrite(sealed, to: lockedURL(id), in: directory)
        // The encrypted file is on the disk and readable: only now the plain one goes.
        guard (try? Data(contentsOf: lockedURL(id))) == sealed else { throw StoreError.encryptionFailed }
        Self.shred(plainURL(id))
    }

    /// Encrypts a plain file as it is (without reading the conversation: a file that cannot be read may hold text too).
    func seal(_ id: UUID, key: LockPublicKey) throws {
        guard let data = try? Data(contentsOf: plainURL(id)) else { throw StoreError.unreadable }
        try writeLocked(data, id: id, key: key)
    }

    // MARK: Deleting

    func delete(_ id: UUID) {
        Self.shred(plainURL(id))
        Self.shred(lockedURL(id))
    }

    func deleteAll() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where !name.hasPrefix(".") || name.hasSuffix(".tmp") {
            Self.shred(directory.appendingPathComponent(name))
        }
    }

    /// Removes the conversations not changed since `cutoff` (all, when it is `nil`, none) except `keeping`. Returns how
    /// many went.
    @discardableResult
    func purge(before cutoff: Date, keeping: Set<UUID> = []) -> Int {
        var removed = 0
        for item in list() {
            let id: UUID
            let date: Date
            switch item {
            case .plain(let itemID, let header, let modified):
                id = itemID
                date = header?.updatedAt ?? modified
            case .locked(let itemID, let modified):
                id = itemID
                date = modified
            }
            guard date < cutoff, !keeping.contains(id) else { continue }
            delete(id)
            removed += 1
        }
        return removed
    }

    // MARK: Files

    /// Writes next to the file and replaces it with one `rename`: a reader sees the old or the new file, never half.
    static func atomicWrite(_ data: Data, to url: URL, in directory: URL) throws {
        let manager = FileManager.default
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw StoreError.io("cannot create a temporary file")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            shred(temporary)
            throw StoreError.io("cannot write")
        }
        guard rename(temporary.path, url.path) == 0 else {
            shred(temporary)
            throw StoreError.io("cannot replace the file")
        }
    }

    /// Overwrites a file with zeros and removes it. Without the zeros the text would stay in the blocks of the file until
    /// something else reuses them (and with snapshots or copy-on-write it may anyway; nothing here can reach those).
    static func shred(_ url: URL) {
        let manager = FileManager.default
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0,
            let handle = try? FileHandle(forWritingTo: url)
        {
            let zeros = Data(count: min(size, 1 << 20))
            var left = size
            while left > 0 {
                let piece = min(left, zeros.count)
                try? handle.write(contentsOf: zeros.prefix(piece))
                left -= piece
            }
            try? handle.synchronize()
            try? handle.close()
        }
        try? manager.removeItem(at: url)
    }
}
