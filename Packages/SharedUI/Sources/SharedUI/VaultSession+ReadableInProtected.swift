import Foundation
import VaultKit

// A file that is readable in a protected folder (it came from elsewhere, or could not be encrypted) is marked and
// offered for protection (docs/16).

extension VaultSession {
    /// The readable files of a protected folder at `path`: the file itself, or everything below a folder.
    public func readableInProtected(_ path: String) -> [String] {
        // The path is looked up once: the views ask while they are drawn, also for large folders.
        guard !lockedFolders.isEmpty, let item = root.item(at: path) else { return [] }
        return readableInProtected(below: item)
    }

    private func readableInProtected(below item: TreeItem) -> [String] {
        if item.isFolder { return item.children.flatMap { readableInProtected(below: $0) } }
        return isReadableInProtected(item) ? [item.id] : []
    }

    /// Whether the row of this file is marked as not encrypted.
    public func isReadableInProtected(_ item: TreeItem) -> Bool {
        !lockedFolders.isEmpty && (item.kind == .note || item.isAttachment) && !item.isLocked
            && !item.isProtectedAttachment && isInLockedFolder(VaultPath.parent(of: item.id))
    }

    /// Encrypts the readable files at `path` (a file or a folder). Returns the sentence about the ones that stay
    /// readable, `nil` when none does.
    public func protectReadable(_ path: String) async -> String? {
        let failed = await lockMovedNotes([(from: path, to: path)]).failed
        guard !failed.isEmpty else { return nil }
        let names = failed.map { VaultPath.name(of: $0) }.joined(separator: ", ")
        return String(
            localized:
                "Some files stay readable (they could not be encrypted, or notes outside the folder use them): \(names)"
        )
    }
}
