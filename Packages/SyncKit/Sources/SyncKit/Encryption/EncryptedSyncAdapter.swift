import Foundation
import LockKit

/// Encrypts any ``SyncAdapter`` (`docs/adr/0007-sifrovani-vaultu.md`): the engine above sees the plain paths, sizes
/// and content of the vault, the store below only encrypted names and files. The engine needs no knowledge of it.
///
/// - Paths: every component is encrypted deterministically and bound to the path above it (``VaultCrypto``), so
///   folders, listings, moves and change cursors of the store keep working.
/// - Content: one AES-256-GCM message per file under a key derived from the vault key and a fresh random salt,
///   authenticated together with the path. A file that was modified, truncated, or moved to another path fails to
///   open (``VaultEncryptionError/corrupted(path:)``); the engine reports that path as failed and keeps the local
///   file.
/// - The listing hides the header and every name that is not an encrypted name of this vault (the files of another
///   client are never taken for vault files, and never overwritten); ``listingIssues()`` tells what was left out.
/// - `contentHash` is dropped (it would be the hash of the ciphertext), and a `move` is a read, a write under the new
///   path and a delete, because the content is bound to its path.
public struct EncryptedSyncAdapter: SyncAdapter {
    private let inner: any SyncAdapter
    private let key: VaultKey
    private let random: any LockRandom
    private let vaultID: String
    private let state: State

    /// `header` is the header the vault was opened with (its vault ID identifies the store).
    init(inner: any SyncAdapter, key: VaultKey, header: VaultHeader, random: any LockRandom) throws {
        guard header.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        self.inner = inner
        self.key = key
        self.random = random
        vaultID = header.vaultID
        state = State()
    }

    /// The store and the vault together: another vault in the same place is another remote for the sync state.
    public var identifier: String { "\(inner.identifier)\(Self.identifierMarker)\(vaultID)" }

    /// The `vaultID` of the header: the server's ID of the vault for ``SharedVaultID``.
    public var headerVaultID: String { vaultID }

    /// What follows the identifier of the store in the identifier of the vault in it.
    static let identifierMarker = "#n62enc:"

    public var capabilities: SyncCapabilities {
        // Folders (#982) keep the capability: their names are encrypted like the folders in the path of a file.
        inner.capabilities.subtracting([.contentHash, .serverSideMove])
    }

    /// Names on the server that the latest listing left out: not an encrypted name of
    /// this vault (a file of another client, a folder moved by the server).
    public func listingIssues() -> [String] { state.issues().map(\.description) }

    /// The same as ``listingIssues()``, with the kind of each, and what the store underneath left out.
    public func listingProblems() async -> [ListingIssue] { await inner.listingProblems() + state.issues() }

    // MARK: SyncAdapter

    public func list(since token: String?) async throws -> RemoteListing {
        let listing = try await inner.list(since: token)
        // A change list that reports the header as deleted (change-token adapters) is the same as a complete listing
        // without it: the vault was reset, the other devices could no longer open what this one would upload. The
        // cursor must not move past it, so nothing is returned to the engine.
        if listing.deleted.contains(VaultHeader.fileName) { throw VaultEncryptionError.headerMissing }
        // What is wrong is what this listing shows: a name that was repaired or removed must not stay reported.
        state.beginListing()
        var sawHeader = false
        var lostNames = false
        var entries: [RemoteFileInfo] = []
        for entry in listing.entries {
            if entry.path == VaultHeader.fileName {
                sawHeader = true
                try await verifyHeader(entry)
                continue
            }
            // Plain metadata of the place, never a file of the vault (the ID of an encrypted vault is its header's).
            if SyncedMetadata.isOutsideEngine(entry.path) { continue }
            guard let path = decrypted(entry.path) else {
                let unopenable = Self.looksLikeToken(entry.path)
                state.noteIssue(ListingIssue(kind: unopenable ? .unopenableName : .foreignName, name: entry.path))
                if unopenable { lostNames = true }
                continue
            }
            // A file too short to be an encrypted one is shown with size 0 and refused when it is read: hiding it
            // would look like a deletion by another device and the local file would be removed.
            entries.append(plain(entry, path: path, size: VaultCrypto.plainSize(ofEncrypted: entry.size) ?? 0))
        }
        let folders = openedFolders(listing.folders, lostNames: &lostNames)
        // A complete listing without the header: the store was reset or tampered with. Nothing may be taken from it.
        if listing.isComplete && !sawHeader { throw VaultEncryptionError.headerMissing }
        // A name that has the shape of ours and does not open (a proxy changed its letter case, a folder was moved by
        // the server, a newer format) is not "deleted". The engine deletes only what a listing names as deleted or
        // lists in full, and takes the cursor from a run without errors, so with such a name the listing says nothing
        // about deletions (`deleted` and `completeFolders` are empty, the listing is not complete) and has no cursor:
        // the next run asks for a complete listing again instead of moving past what was not understood.
        if lostNames {
            return RemoteListing(
                entries: entries.sorted { $0.path < $1.path }, deleted: [], token: nil, isComplete: false,
                completeFolders: [], folders: folders)
        }
        return RemoteListing(
            entries: entries.sorted { $0.path < $1.path }, deleted: decryptedPaths(listing.deleted),
            token: listing.token, isComplete: listing.isComplete,
            completeFolders: decryptedPaths(listing.completeFolders), folders: folders)
    }

    /// The plain paths of the folders of a listing (#982). A folder that is not one of this vault is left out without a
    /// word: it holds nothing of the vault (a foreign file in it is reported as such), and the empty `.note62` collection
    /// that the check of a conversion leaves in a new place must not make that place look taken. One that has the shape
    /// of ours and does not open is reported and stops deletions as such a file does.
    private func openedFolders(_ names: [String], lostNames: inout Bool) -> [String] {
        var folders: [String] = []
        for name in names {
            if let path = decrypted(name) {
                folders.append(path)
            } else if Self.looksLikeToken(name) {
                state.noteIssue(ListingIssue(kind: .unopenableName, name: name))
                lostNames = true
            }
        }
        return folders.sorted()
    }

    private func checkedStat(_ path: String) async throws -> RemoteFileInfo? {
        let encrypted = try encrypt(path)
        guard let info = try await translated(path, { try await inner.stat(encrypted) }) else { return nil }
        return plain(info, path: path, size: VaultCrypto.plainSize(ofEncrypted: info.size) ?? 0)
    }

    private func checkedRead(_ path: String) async throws -> RemoteFile {
        let encrypted = try encrypt(path)
        let file = try await translated(path) { try await inner.read(encrypted) }
        let data = try VaultCrypto.decryptFile(file.data, path: path, key: key)
        return RemoteFile(info: plain(file.info, path: path, size: Int64(data.count)), data: data)
    }

    private func checkedWrite(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        let sealed = try VaultCrypto.encryptFile(data, path: path, key: key, salt: try salt())
        let encrypted = try encrypt(path)
        let info = try await translated(path) { try await inner.write(encrypted, data: sealed, condition: condition) }
        return plain(info, path: path, size: Int64(data.count))
    }

    /// The content is bound to its path, so a server-side move would leave a file that does not open: the file is
    /// read, sealed for the new path, written without overwriting, and the old one deleted if it is still the version
    /// that was read. When the delete fails after the write, both exist; the engine takes the new path as a new file
    /// with the same content and the old one as changed, and loses nothing.
    private func checkedMove(from source: String, to destination: String) async throws -> RemoteFileInfo {
        let target = try encrypt(destination)
        let file = try await checkedRead(source)
        let existing = try await translated(destination) { try await inner.stat(target) }
        if existing != nil { throw SyncAdapterError.alreadyExists(destination) }
        let sealed = try VaultCrypto.encryptFile(file.data, path: destination, key: key, salt: try salt())
        let written: RemoteFileInfo
        do {
            written = try await translated(destination) {
                try await inner.write(target, data: sealed, condition: .createOnly)
            }
        } catch SyncAdapterError.preconditionFailed {
            throw SyncAdapterError.alreadyExists(destination)
        }
        let origin = try encrypt(source)
        if !inner.capabilities.contains(.conditionalWrite) {
            // The store ignores `ifVersion` on delete, so look first (best effort, as the engine does before its own
            // deletes): when another device changed the source while the target was written, both paths stay and the
            // engine decides about them in the next step. Deleting would remove the newer content.
            let current = try await translated(source) { try await inner.stat(origin) }
            if let current, !RemoteVersion.same(current.version, file.info.version) {
                throw SyncAdapterError.preconditionFailed(source)
            }
        }
        try await translated(source) { try await inner.delete(origin, ifVersion: file.info.version) }
        return plain(written, path: destination, size: Int64(file.data.count))
    }

    private func checkedDelete(_ path: String, ifVersion version: String?) async throws {
        let encrypted = try encrypt(path)
        try await translated(path) { try await inner.delete(encrypted, ifVersion: version) }
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? {
        try await rejecting { try await checkedStat(path) }
    }

    public func read(_ path: String) async throws -> RemoteFile {
        try await rejecting { try await checkedRead(path) }
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await rejecting { try await checkedWrite(path, data: data, condition: condition) }
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await rejecting { try await checkedMove(from: source, to: destination) }
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        try await rejecting { try await checkedDelete(path, ifVersion: version) }
    }

    /// The store gets the encrypted path, so no folder name reaches it in plain text (#982).
    public func createFolder(_ path: String) async throws {
        try await rejecting {
            let encrypted = try encrypt(path)
            try await translated(path) { try await inner.createFolder(encrypted) }
        }
    }

    @discardableResult
    public func deleteFolder(_ path: String) async throws -> Bool {
        try await rejecting {
            let encrypted = try encrypt(path)
            return try await translated(path) { try await inner.deleteFolder(encrypted) }
        }
    }

    /// A damaged or unusable file, a name that cannot be encrypted: the engine must treat it as a problem of that
    /// one path (`rejected`), not as an error of the whole run. A throw of anything else would stop every run
    /// that touches the path, again and again.
    private func rejecting<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as VaultEncryptionError {
            throw SyncAdapterError.rejected(error.description)
        }
    }

    // MARK: Helpers

    /// Errors of the store name the encrypted path; the engine knows the plain one.
    private func translated<T>(_ path: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as SyncAdapterError {
            switch error {
            case .preconditionFailed: throw SyncAdapterError.preconditionFailed(path)
            case .notFound: throw SyncAdapterError.notFound(path)
            case .alreadyExists: throw SyncAdapterError.alreadyExists(path)
            case .tooLarge: throw SyncAdapterError.tooLarge(path)
            default: throw error
            }
        }
    }

    private func encrypt(_ path: String) throws -> String { try VaultCrypto.encryptPath(path, key: key) }

    /// Whether `path` can be stored under this vault at all (a name over the limit cannot): the error is the one a
    /// write would answer with, so a long upload can be refused before it starts.
    func validate(path: String) throws { _ = try encrypt(path) }

    private func plain(_ info: RemoteFileInfo, path: String, size: Int64) -> RemoteFileInfo {
        RemoteFileInfo(
            path: path, version: info.version, size: size, contentHash: nil, isRacy: info.isRacy,
            modified: info.modified)
    }

    /// Shape of an encrypted name: Base64URL components of at least the shortest token (a file of another client
    /// has a dot, a space or a short name).
    private static func looksLikeToken(_ name: String) -> Bool {
        name.split(separator: "/", omittingEmptySubsequences: false).contains {
            $0.count >= 23 && $0.utf8.allSatisfy(Base64URL.isAlphabet)
        }
    }

    private func decryptedPaths(_ paths: [String]) -> [String] {
        paths.compactMap { $0 == VaultHeader.fileName ? nil : decrypted($0) }
    }

    /// The plain path of a name on the server; `nil` when it is not one of this vault (or not in NFC, which no
    /// path of the engine is).
    private func decrypted(_ name: String) -> String? {
        guard let path = try? VaultCrypto.decryptPath(name, key: key),
            path == path.precomposedStringWithCanonicalMapping
        else { return nil }
        return path
    }

    private func salt() throws -> Data {
        let bytes = random.bytes(VaultCrypto.saltLength)
        guard bytes.count == VaultCrypto.saltLength else { throw VaultEncryptionError.randomSourceFailure }
        return Data(bytes)
    }

    /// The header of the store changed since it was seen (another device changed the password, or the store holds
    /// another vault now). Only the vault ID matters here: it must still be ours.
    private func verifyHeader(_ entry: RemoteFileInfo) async throws {
        // A "racy" version (an ETag from size and time in seconds, a weak one) may stay the same when the header is
        // replaced by one of the same size in the same tick, so it is neither trusted as a cache key nor remembered:
        // the header is read and compared every time while the store reports it.
        guard entry.isRacy || state.headerVersion(differsFrom: entry.version) else { return }
        let file = try await inner.read(VaultHeader.fileName)
        let header = try VaultHeader.parse(file.data)
        guard header.vaultID == vaultID, header.matches(key) else { throw VaultEncryptionError.vaultChanged }
        state.setHeaderVersion(entry.isRacy || file.info.isRacy ? nil : file.info.version)
    }

    /// What the adapter learns while it works (a value type adapter shares it between copies).
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var version: String?
        /// How many names of one kind are kept (the kinds are always all kept).
        static let limitPerKind = 1000
        private var skipped: [ListingIssue] = []

        func beginListing() {
            lock.lock()
            defer { lock.unlock() }
            skipped = []
        }

        func noteIssue(_ issue: ListingIssue) {
            lock.lock()
            defer { lock.unlock() }
            // The limit is per kind: a flood of foreign files must not hide a name that stops deletions.
            guard skipped.filter({ $0.kind == issue.kind }).count < Self.limitPerKind, !skipped.contains(issue) else {
                return
            }
            skipped.append(issue)
        }

        func issues() -> [ListingIssue] {
            lock.lock()
            defer { lock.unlock() }
            return skipped
        }

        func headerVersion(differsFrom other: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return version != other
        }

        func setHeaderVersion(_ value: String?) {
            lock.lock()
            defer { lock.unlock() }
            version = value
        }
    }
}

/// For a client that works without encryption: refuses to synchronize with a remote store that is an encrypted vault,
/// before the engine downloads a single opaque file into the vault or uploads a readable one next to them.
public struct PlaintextGuardAdapter: SyncAdapter {
    private let inner: any SyncAdapter

    public init(_ inner: any SyncAdapter) { self.inner = inner }

    public var identifier: String { inner.identifier }
    public var capabilities: SyncCapabilities { inner.capabilities }

    public func list(since token: String?) async throws -> RemoteListing {
        let listing = try await inner.list(since: token)
        if listing.entries.contains(where: { $0.path == VaultHeader.fileName }) {
            throw VaultEncryptionError.remoteIsEncrypted
        }
        return listing
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? { try await inner.stat(path) }
    public func listingProblems() async -> [ListingIssue] { await inner.listingProblems() }
    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        try await inner.removeUnaddressableName(issue)
    }
    public func read(_ path: String) async throws -> RemoteFile { try await inner.read(path) }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await inner.write(path, data: data, condition: condition)
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await inner.move(from: source, to: destination)
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        try await inner.delete(path, ifVersion: version)
    }

    public func createFolder(_ path: String) async throws { try await inner.createFolder(path) }
    public func deleteFolder(_ path: String) async throws -> Bool { try await inner.deleteFolder(path) }
}
