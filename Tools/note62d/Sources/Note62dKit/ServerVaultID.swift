import Foundation
import SyncKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The shared ID of a vault the server serves (#1008, docs/13): the ID the clients see, not the server's own
/// `vault.json`. The server is the server side of the synchronization, so its file is the one the clients read:
/// `.note62/vault-id.json` (``SyncedMetadata/vaultIDFile``), or, with the encrypted transport, the `vaultID` of
/// the header the clients get as `n62-vault.json`.
///
/// The server keeps its own state (index, history, the encryption folder) under the ID of its `vault.json`; only
/// what it tells others uses the shared ID.
enum ServerVaultID {
    /// The shared ID from the file in the vault. A vault set up on the server first has no file yet: the server
    /// writes its own ID there (never over a file a client wrote meanwhile). A file that holds no ID is left as it
    /// is and the server's own ID is used, which the log says.
    static func ensure(in vault: Vault, log: @Sendable (String) -> Void) -> UUID {
        let url = vault.rootURL.appendingPathComponent(SyncedMetadata.vaultIDFile)
        if let id = read(url, log: log) { return id }
        if FileManager.default.fileExists(atPath: url.path) { return vault.id }
        do {
            if try createExclusively(SharedVaultID.encode(vault.id), at: url) { return vault.id }
        } catch {
            log("the shared ID of the vault cannot be written (\(error)); the vault's own ID is used")
            return vault.id
        }
        // A client was faster.
        return read(url, log: log) ?? vault.id
    }

    /// The shared ID of a vault served with the encrypted transport: the one of its header.
    static func of(_ transport: EncryptedTransport) -> UUID? {
        SharedVaultID.id(ofHeaderVaultID: transport.cipher.vaultID)
    }

    /// The ID the clients see: the header's with the encrypted transport, else the one of the file.
    static func shared(_ transport: TransportMode, fileID: UUID) -> UUID {
        if case .encrypted(let encrypted) = transport, let headerID = of(encrypted) { return headerID }
        return fileID
    }

    /// An upload of the shared ID file (``LockMetadata/isVaultIDFile(_:)``): it is only ever created (412 like
    /// `If-None-Match: *`), and only with an ID in it, since every client would adopt what is there.
    static func check(_ upload: DAVStore.Upload, exists: Bool) throws {
        if exists { throw DAVStore.Failure.preconditionFailed }
        guard let data = FileManager.default.contents(atPath: upload.temporary.path), data.count <= 1024,
            SharedVaultID.decode(data) != nil
        else { throw DAVStore.Failure.forbidden }
    }

    private static func read(_ url: URL, log: @Sendable (String) -> Void) -> UUID? {
        guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
        guard let id = SharedVaultID.decode(data) else {
            log("\(SyncedMetadata.vaultIDFile) holds no vault ID; the vault's own ID is used")
            return nil
        }
        return id
    }

    /// Writes `data` at `url` unless something is there: a temporary file linked to the name, so the name never
    /// shows half a file. Returns false when the name was taken.
    private static func createExclusively(_ data: Data, at url: URL) throws -> Bool {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(DAVStore.temporaryPrefix + UUID().uuidString)
        try data.write(to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        if link(temporary.path, url.path) == 0 { return true }
        if errno == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
