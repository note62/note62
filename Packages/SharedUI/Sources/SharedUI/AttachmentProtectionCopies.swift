import Foundation
import LockKit
import VaultKit

extension AttachmentProtection {
    /// ``encryptCopy(vault:path:copyName:key:session:)`` for a name the plan chose from a snapshot of the tree: a file
    /// of that plain name that appeared since (a synchronization, another app) is not the copy, and a link redirected
    /// to the name would show that file. The copy is refused before anything is written.
    static func encryptFreshCopy(
        vault: Vault, path: String, copyName: String, key: LockPublicKey, session: LockSession?
    ) -> Result<String, AttachmentIssue.Reason> {
        let plain = VaultPath.join(VaultPath.parent(of: path), copyName)
        if let url = try? vault.url(for: plain), (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil {
            return .failure(.destinationExists)
        }
        return encryptCopy(vault: vault, path: path, copyName: copyName, key: key, session: session)
    }
}
