import Foundation
import GRDB

extension VaultIndex {
    /// Gives the index in `directory` the vault ID `to` when it has `from` (the vault adopted the shared ID of its
    /// server, #1008): ``open(vault:directory:mode:)`` would take it for the index of another vault and build it
    /// anew, losing the text read from attachments and the embeddings. Nothing happens without a database or with
    /// another ID in it; running it again changes nothing.
    public static func replaceVaultID(from: UUID, to: UUID, in directory: URL) throws {
        let file = directory.appendingPathComponent(databaseFileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        var configuration = Configuration()
        configuration.label = "Note62.index.vaultID"
        configuration.busyMode = .timeout(10)
        let queue = try DatabaseQueue(path: file.path, configuration: configuration)
        defer { try? queue.close() }
        try queue.write { db in
            guard try db.tableExists("meta") else { return }
            try db.execute(
                sql: "UPDATE meta SET value = ? WHERE key = 'vaultID' AND value = ?",
                arguments: [to.uuidString, from.uuidString])
        }
    }
}
