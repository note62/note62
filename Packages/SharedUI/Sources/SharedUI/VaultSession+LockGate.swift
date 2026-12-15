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

    /// The attachments that are encrypted and removed are held like the notes: another window's save of one waits or
    /// is refused, so it is never lost between the check of the file and its removal. Returns all held paths.
    func holdExclusiveAttachments(of plan: AttachmentProtectionPlan, besides notes: Set<String>) -> Set<String> {
        let held = notes.union(plan.exclusive.map(VaultPath.normalized))
        vault.lockGate.begin(held.subtracting(notes))
        return held
    }
}
