import VaultKit

extension VaultSession {
    /// Notes being locked right now (normalized paths, in any window of this vault): they cannot be opened, and
    /// ``Vault`` refuses every write to them, so nothing rewrites the plain file. Kept in the vault (docs/16).
    var pathsBeingLocked: Set<String> {
        get { vault.lockGate.paths }
        set {
            let current = vault.lockGate.paths
            vault.lockGate.end(current.subtracting(newValue))
            vault.lockGate.begin(newValue.subtracting(current))
        }
    }
}
