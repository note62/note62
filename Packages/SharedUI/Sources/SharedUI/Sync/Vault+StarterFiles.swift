import Foundation
import SyncKit
import VaultKit

extension Vault {
    /// Records the file the app has just written into a new vault as a starter file (#976): its path and the hash of
    /// the bytes on disk. The first synchronization against a server that already holds a vault removes it again
    /// while it is untouched (``SyncEngine``). A file that cannot be read is not recorded and stays a note.
    public func recordStarterFile(_ path: String) {
        guard let url = try? url(for: path), let data = try? Data(contentsOf: url) else { return }
        recordStarterFile(path: path, sha256: ContentHash.sha256Hex(data))
    }
}
