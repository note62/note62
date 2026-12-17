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
/// - Per conversation: `<id>.json` (the conversation) with `<id>.meta` (the header the list and the protection of notes
///   read: the title, the date, the notes it holds), or `<id>.json.n62lock` when the conversation holds the text of a
///   note that was protected with a password (the container of docs/16, encrypted with the public key of the vault),
///   with a `<id>.meta` that holds only the date.
/// - Every write is atomic (a temporary file in the folder, `fsync`, `rename`), the files are readable by the user only.
/// - A damaged or unknown file never breaks the list: it is skipped.
/// - A plain file that was replaced by an encrypted one is overwritten with zeros before it is removed. A file system
///   with snapshots or copy-on-write (APFS) may keep older blocks; the history cannot reach them.
struct AgentHistoryStore: Sendable {
    let directory: URL

    private static let queues = NSLock()
    nonisolated(unsafe) private static var queueByFolder: [String: DispatchQueue] = [:]

    /// The queue every use of the folder runs on, shared by all windows (models) of the same folder: a write of one
    /// window can then never run between the check and the sealing of another, so no readable copy is left behind.
    /// A window that uses the queue also tells which conversations it shows (`registering`), so no retention purge of
    /// another window removes them.
    /// Without a folder (no history) the window has a queue of its own.
    static func queue(for directory: URL?, registering shown: ShownConversationIDs? = nil) -> DispatchQueue {
        guard let directory else { return DispatchQueue(label: "note62.agent-history") }
        if let shown { register(shown, for: directory) }
        let key = Self.key(of: directory)
        return queues.withLock {
            if let queue = queueByFolder[key] { return queue }
            let queue = DispatchQueue(label: "note62.agent-history")
            queueByFolder[key] = queue
            return queue
        }
    }

    private nonisolated(unsafe) static var protectedByFolder: [String: [String: TimeInterval]] = [:]
    private nonisolated(unsafe) static var deletedByFolder: [String: Set<UUID>] = [:]
    private nonisolated(unsafe) static var shownByFolder: [String: [WeakShown]] = [:]

    /// How long a note protected in this process counts as newly protected for the windows that have evidence the disk does
    /// not show yet (a conversation is written at the latest a few seconds after it changes).
    static let protectionMemory: TimeInterval = 60
    /// A clock that stands still while the Mac sleeps (the memory of the registry is time the app was awake).
    static func clock() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private final class WeakShown {
        weak var ids: ShownConversationIDs?
        init(_ ids: ShownConversationIDs) { self.ids = ids }
    }

    private static func key(of directory: URL) -> String {
        directory.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Notes that were protected in this process while the folder was in use, whichever window did it. A window that has
    /// not written its newest evidence to the disk yet checks it against these before it writes the conversation readable:
    /// the sealing of the other window could only see the headers that were on the disk. They are forgotten after
    /// `protectionMemory`: a note unlocked for good or renamed afterwards does not seal conversations for ever.
    static func noteProtected(
        _ paths: Set<String>, for directory: URL, at time: TimeInterval = AgentHistoryStore.clock()
    ) {
        queues.withLock {
            for path in paths { protectedByFolder[key(of: directory), default: [:]][path] = time }
        }
    }

    /// Takes the paths out of the memory again: the protection was asked about and the person refused it, so no window
    /// may treat them as protected (and seal or delete conversations for them) until the note is really locked.
    static func retractProtected(_ paths: Set<String>, for directory: URL) {
        queues.withLock {
            for path in paths { protectedByFolder[key(of: directory)]?[path] = nil }
        }
    }

    static func newlyProtected(for directory: URL, now: TimeInterval = AgentHistoryStore.clock()) -> Set<String> {
        queues.withLock {
            let folder = key(of: directory)
            let fresh = (protectedByFolder[folder] ?? [:]).filter { now - $0.value < protectionMemory }
            protectedByFolder[folder] = fresh
            return Set(fresh.keys)
        }
    }

    /// Conversations that were deleted in this process, whichever window did it. A window that still has one open (it
    /// is only on the screen of that window) must not write it again, or the person would find it in the history
    /// after deleting it. UUIDs are not reused, so the memory is for the life of the process.
    static func noteDeleted(_ ids: Set<UUID>, for directory: URL) {
        queues.withLock { deletedByFolder[key(of: directory), default: []].formUnion(ids) }
    }

    static func wasDeleted(_ id: UUID, for directory: URL) -> Bool {
        queues.withLock { deletedByFolder[key(of: directory)]?.contains(id) ?? false }
    }

    /// The conversations that any window over the folder shows, so no window purges what another one has open.
    static func register(_ ids: ShownConversationIDs, for directory: URL) {
        queues.withLock { shownByFolder[key(of: directory), default: []].append(WeakShown(ids)) }
    }

    static func shownIDs(for directory: URL) -> Set<UUID> {
        queues.withLock {
            let folder = key(of: directory)
            let live = (shownByFolder[folder] ?? []).filter { $0.ids != nil }
            shownByFolder[folder] = live
            return live.reduce(into: Set<UUID>()) { $0.formUnion($1.ids?.all ?? []) }
        }
    }

    static let plainSuffix = ".json"
    static let lockedSuffix = ".json.n62lock"
    static let metaSuffix = ".meta"
    /// A header larger than this is not read.
    static let maximumMetaBytes = 256 * 1_024
    /// Files larger than this are not read (a damaged or hostile file).
    static let maximumFileBytes = 32 * 1_048_576
    /// A conversation larger than this loses its oldest entries when it is saved.
    static let maximumRecordBytes = 8 * 1_048_576

    /// `<Application Support>/Note62/<vaultID>/agent-history.noindex`.
    static func directory(vault: UUID, applicationSupport: URL) -> URL {
        VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vault)
            .appendingPathComponent("agent-history.noindex", isDirectory: true)
    }

    /// What a file of the history is.
    enum Item: Sendable {
        /// A plain conversation; the header is `nil` when the files cannot be read (damaged, or a newer version).
        case plain(id: UUID, header: ConversationHeader?, modified: Date)
        /// An encrypted conversation and the date it was last changed.
        case locked(id: UUID, modified: Date)
    }

    enum StoreError: Error, Equatable {
        case unreadable
        case encryptionFailed
        /// The conversation was deleted (in this or another window): it is not written again.
        case deleted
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

    private func metaURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + Self.metaSuffix) }

    /// The conversations in the folder, read from the small headers (the conversation itself is read only when there is
    /// no header). A plain file next to an encrypted one of the same conversation is what a sealing that was interrupted
    /// left: it is removed.
    func list() -> [Item] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var plain: Set<UUID> = []
        var locked: Set<UUID> = []
        var metas: Set<UUID> = []
        for name in names where !name.hasPrefix(".") {
            if let id = Self.id(of: name, suffix: Self.lockedSuffix) {
                locked.insert(id)
            } else if let id = Self.id(of: name, suffix: Self.plainSuffix) {
                plain.insert(id)
            } else if let id = Self.id(of: name, suffix: Self.metaSuffix) {
                metas.insert(id)
            }
        }
        var items: [Item] = []
        for id in locked {
            if plain.contains(id) { Self.shred(plainURL(id)) }
            var header = readHeader(id)
            if let stale = header, stale.isLocked != true {
                // A sealing that was interrupted (or two windows at once) left the header of the plain conversation, which
                // names it, next to the encrypted one: it shrinks to the date.
                Self.shred(metaURL(id))
                let shrunk = ConversationHeader.locked(id: id, updatedAt: stale.updatedAt)
                try? writeHeader(shrunk)
                header = shrunk
            } else if header == nil, metas.contains(id) {
                // A header that cannot be read (damaged, or of another version) next to an encrypted conversation: it may
                // name notes, and the date comes from the file.
                Self.shred(metaURL(id))
            }
            items.append(.locked(id: id, modified: header?.updatedAt ?? Self.modified(lockedURL(id))))
        }
        for id in plain where !locked.contains(id) {
            items.append(.plain(id: id, header: plainHeader(id), modified: Self.modified(plainURL(id))))
        }
        // A header of a conversation that is gone says what was in it.
        for id in metas where !plain.contains(id) && !locked.contains(id) { Self.shred(metaURL(id)) }
        return items
    }

    /// The conversation a file name belongs to (`<id><suffix>`).
    private static func id(of name: String, suffix: String) -> UUID? {
        guard name.hasSuffix(suffix) else { return nil }
        return UUID(uuidString: String(name.dropLast(suffix.count)))
    }

    /// Whether the conversation is encrypted on the disk.
    func isLocked(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: lockedURL(id).path) }

    /// Temporary files of writes that never finished. They may hold a conversation, so they go soon: a write takes
    /// milliseconds, so one older than `age` is not under way (the file of another window's write is not touched).
    /// Returns how many files were left because they are younger than `age`: they are to be looked at again later.
    @discardableResult
    func removeStrayTemporaryFiles(olderThan age: TimeInterval = 30, now: Date = Date()) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return 0 }
        var skipped = 0
        for name in names where name.hasPrefix(".") && name.hasSuffix(".tmp") {
            let url = directory.appendingPathComponent(name)
            if now.timeIntervalSince(Self.modified(url)) >= age {
                Self.shred(url)
            } else {
                skipped += 1
            }
        }
        return skipped
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// The header file as it is (the one of an encrypted conversation holds only the date).
    private func readHeader(_ id: UUID) -> ConversationHeader? {
        guard let data = Self.readBounded(metaURL(id), limit: Self.maximumMetaBytes),
            let header = try? ConversationRecord.makeDecoder().decode(ConversationHeader.self, from: data),
            header.version == ConversationRecord.currentVersion, header.id == id
        else { return nil }
        return header
    }

    /// The header of a plain conversation. Without a readable header file it is made from the conversation, and what it
    /// held is not known: the evidence is open ended, so any note protected later counts (fail closed).
    func plainHeader(_ id: UUID) -> ConversationHeader? {
        if let header = readHeader(id), header.isLocked != true, header.evidence != nil { return header }
        guard let record = try? readPlain(id) else { return nil }
        var evidence = ConversationEvidence()
        evidence.isOpenEnded = true
        return .plain(of: record, evidence: evidence, started: [])
    }

    private static func readBounded(_ url: URL, limit: Int = maximumFileBytes) -> Data? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limit, let data = try? Data(contentsOf: url) else { return nil }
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

    /// Writes the conversation and its header.
    func writePlain(_ record: ConversationRecord, evidence: ConversationEvidence, started: Set<String>) throws {
        guard !Self.wasDeleted(record.id, for: directory) else { throw StoreError.deleted }
        try prepare()
        // The header first: when the conversation does not follow, the header names at least as many notes as it holds
        // (the evidence only grows), never fewer.
        try writeHeader(.plain(of: record, evidence: evidence, started: started))
        try Self.atomicWrite(try Self.encode(record), to: plainURL(record.id), in: directory)
    }

    /// Writes only the header of a plain conversation (the notes it holds moved, or less is protected now).
    func writeHeader(_ header: ConversationHeader) throws {
        guard !Self.wasDeleted(header.id, for: directory) else { throw StoreError.deleted }
        try prepare()
        let data = try ConversationRecord.makeEncoder().encode(header)
        try Self.atomicWrite(data, to: metaURL(header.id), in: directory)
    }

    /// Writes the conversation encrypted with the public key of the lock and removes the plain files of it. The plain
    /// text is never written again for a conversation that is encrypted.
    func writeLocked(_ record: ConversationRecord, key: LockPublicKey) throws {
        try writeLocked(try Self.encode(record), id: record.id, updatedAt: record.updatedAt, key: key)
    }

    private func writeLocked(_ plain: Data, id: UUID, updatedAt: Date, key: LockPublicKey) throws {
        guard !Self.wasDeleted(id, for: directory) else { throw StoreError.deleted }
        try prepare()
        let sealed: Data
        do { sealed = try LockedFile.encrypt(plain, to: key) } catch { throw StoreError.encryptionFailed }
        try Self.atomicWrite(sealed, to: lockedURL(id), in: directory)
        // The encrypted file is on the disk and readable: only now the plain ones go.
        guard (try? Data(contentsOf: lockedURL(id))) == sealed else { throw StoreError.encryptionFailed }
        // The conversation is encrypted and readable now, so what follows may not fail the sealing (a missing header only
        // costs the date, which then comes from the file). The header of the plain conversation names it: it is
        // overwritten with the date alone.
        Self.shred(metaURL(id))
        try? writeHeader(.locked(id: id, updatedAt: updatedAt))
        Self.shred(plainURL(id))
    }

    /// Encrypts a plain file as it is (without reading the conversation: a file that cannot be read may hold text too).
    /// The date of the conversation stays the one it had.
    func seal(_ id: UUID, key: LockPublicKey) throws {
        guard let data = try? Data(contentsOf: plainURL(id)) else { throw StoreError.unreadable }
        let date = plainHeader(id)?.updatedAt ?? Self.modified(plainURL(id))
        try writeLocked(data, id: id, updatedAt: date, key: key)
    }

    // MARK: Deleting

    /// Removes the conversation (and overwrites it); returns whether there was anything to remove.
    @discardableResult
    func delete(_ id: UUID) -> Bool {
        let existed = hasPlain(id) || isLocked(id)
        Self.shred(plainURL(id))
        Self.shred(lockedURL(id))
        Self.shred(metaURL(id))
        return existed
    }

    func hasPlain(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: plainURL(id).path) }

    func deleteAll() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        // `last-used.state` holds only ids; its conversation is gone with the files, the agent stays.
        for name in names where name != LastUsedState.fileName && (!name.hasPrefix(".") || name.hasSuffix(".tmp")) {
            Self.shred(directory.appendingPathComponent(name))
        }
    }

    /// Removes the conversations not changed since `cutoff`, except `keeping`. Returns how many went.
    @discardableResult
    func purge(before cutoff: Date, keeping: Set<UUID> = []) -> Int {
        var removed = 0
        for item in list() {
            let id: UUID
            let date: Date
            switch item {
            case .plain(let itemID, let header, _):
                // An unreadable header (damaged, or of a newer version) is never judged by a date: it is not ours to delete.
                guard let header else { continue }
                id = itemID
                date = header.updatedAt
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
        let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        if size > 0, let handle = try? FileHandle(forWritingTo: url) {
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

/// Looks again for temporary files that were too young to remove, until none is left. It runs on the queue of the
/// history; `stop()` ends the repeating when the window goes.
final class StrayTemporaryCleanup: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var scheduled = false
    private var age: TimeInterval
    private var delay: TimeInterval

    init(age: TimeInterval = 30, delay: TimeInterval = 31) {
        self.age = age
        self.delay = delay
    }

    /// Tests: a short age and delay instead of waiting half a minute.
    func configure(age: TimeInterval, delay: TimeInterval) {
        lock.withLock {
            self.age = age
            self.delay = delay
        }
    }

    func start() { lock.withLock { stopped = false } }

    func stop() { lock.withLock { stopped = true } }

    /// One pass over the folder; when files were left, another one is queued for after the limit.
    func run(_ store: AgentHistoryStore, on queue: DispatchQueue) {
        let (age, delay) = lock.withLock { (self.age, self.delay) }
        let skipped = store.removeStrayTemporaryFiles(olderThan: age)
        guard skipped > 0 else { return }
        let shouldSchedule = lock.withLock { () -> Bool in
            guard !stopped, !scheduled else { return false }
            scheduled = true
            return true
        }
        guard shouldSchedule else { return }
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            lock.withLock { scheduled = false }
            guard !lock.withLock({ stopped }) else { return }
            run(store, on: queue)
        }
    }
}
