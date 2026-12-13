import Foundation

extension ACPPromptBlock {
    /// A note of a remote agent: named by its vault-relative path. No local path and no content leave the device;
    /// the agent reads its own copy of the vault on the server.
    static func vaultNote(_ path: String) -> ACPPromptBlock { .text("Note in the vault: \(path)") }
}
