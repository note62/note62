import Foundation
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The mark `note62d encryption init` leaves in the vault: `.note62/encryption-required`, holding the vault ID and
/// nothing secret. The server takes its existence for `required` (ADR 0008), so the encrypted transport stays
/// required when the state folder is lost (a volume that is not mounted after an update) and nobody has set
/// `required` in the configuration: the vault itself stays, the state folder does not.
///
/// It lies in the metadata folder of the vault, which nothing serves: the WebDAV store hides it (and with it the
/// log of changes), the vault API of MCP and the agents refuses every path in it, and the tree, the watcher and the
/// index leave it out.
enum EncryptionMarker {
    static let fileName = "encryption-required"

    static func url(in vault: URL) -> URL {
        vault.appendingPathComponent(Vault.metadataFolderName, isDirectory: true).appendingPathComponent(fileName)
    }

    /// Is the vault marked? A mark that cannot be examined counts as present: the safe side is the locked one.
    static func isSet(in vault: URL) -> Bool {
        if case .missing = Presence.of(url(in: vault)) { return false }
        return true
    }

    static func write(vaultID: UUID, in vault: URL) throws {
        let target = url(in: vault)
        guard !isSet(in: vault) else { return }
        try Data((vaultID.uuidString + "\n").utf8).write(to: target, options: .atomic)
    }

    static func remove(in vault: URL) throws {
        guard isSet(in: vault) else { return }
        try FileManager.default.removeItem(at: url(in: vault))
    }
}

extension TransportFiles {
    /// The state folder the files live in.
    var state: URL { directory.deletingLastPathComponent() }

    /// The commands write files that the server reads and replaces, so they have to run as the user that owns the
    /// state folder (the user of the server): as another one (root, typically) the files would belong to that one and
    /// the server would no longer read them, or could not clean a folder the command made. A state folder that does
    /// not exist yet is made by the first command: its owner would be the user of the command, so the owner of the
    /// vault folder (which the server user can write) stands in for it.
    func requireOwner(vault: URL, effectiveUser: uid_t = geteuid()) throws {
        var info = stat()
        let place = stat(state.path, &info) == 0 ? state : vault
        guard place == state || stat(vault.path, &info) == 0, info.st_uid != effectiveUser else { return }
        throw ConfigurationError(
            "The folder \(place.path) belongs to another user (\(info.st_uid)) than the one that runs this command "
                + "(\(effectiveUser)): run it as the user of the server, otherwise the server could not read "
                + "or replace the files.")
    }
}
