import Foundation
import VaultKit

/// The files of `.note62/` that travel with the vault (`docs/06-sync.md`). The rest of `.note62/` (`vault.json`,
/// settings, views, the local task folders) is local to the device and never synchronized. This is the one list of
/// the exceptions; a new exception is added here.
///
/// - The lock state and the lock journal (``LockStatePaths``): handed to the engine by the local store when lock
///   support is on, and synchronized by the engine in its fixed order.
/// - The CSS snippets (``SnippetPaths``, #1009): handed to the engine always and synchronized like notes.
/// - The marks of the journals (``JournalPaths``, ADR 0015): handed to the engine always; two changes of one mark
///   are merged, and a server that refuses them does not fail the run.
/// - The shared ID of the vault (``vaultIDFile``, #1008): never compared by the engine. ``SharedVaultID`` reads it
///   from the server and creates it there when it is missing; the local copy of the ID is `vault.json`.
public enum SyncedMetadata {
    /// `.note62/vault-id.json` on the server: `{"vaultID": "<uuid>"}`.
    public static let vaultIDFile = ".note62/vault-id.json"

    /// A file of `.note62/` the engine synchronizes: the lock state (with lock support on), a CSS snippet or the
    /// mark of a journal.
    static func isSyncedByEngine(_ path: String) -> Bool {
        isConfiguration(path) || SnippetPaths.isSnippet(path)
    }

    /// A synchronized file that is no content of the user: its old versions go neither to the history nor to the
    /// trash, it is never copied on a conflict, and the safeguards and the first-sync choice do not count it.
    static func isConfiguration(_ path: String) -> Bool {
        LockStatePaths.isSynced(path) || JournalPaths.isMark(path)
    }

    /// A file of `.note62/` that travels with the vault but that the engine leaves alone: not listed, not compared,
    /// not downloaded, and it does not hold back the change token.
    static func isOutsideEngine(_ path: String) -> Bool { path == vaultIDFile }

    /// The files of a listing that are the vault's content: without the ones outside the engine, so a place that
    /// holds only the shared ID counts as empty (a new `note62d` writes it at its start).
    static func content(of listing: RemoteListing) -> [RemoteFileInfo] {
        listing.entries.filter { !isOutsideEngine(VaultPath.normalized($0.path)) }
    }
}
