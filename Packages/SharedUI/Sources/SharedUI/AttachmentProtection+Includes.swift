import Foundation
import LockKit
import PreviewKit
import VaultKit

// The files a note uses without linking to them: the ones its PlantUML diagrams include (docs/04, docs/16).

extension AttachmentProtection {
    /// What is needed to tell which files a note uses: the vault as it is now and, to read protected files that a
    /// diagram includes through another, an unlocked session.
    struct UsageContext {
        let index: NoteLinkIndex
        let tree: TreeItem
        let vault: Vault
        let session: LockSession?
    }

    /// The files of the vault that the PlantUML blocks of `text` (the text of `note`) really include through `!include`
    /// (the same rules as the preview, so a line in a comment, a library or an address is not one), as stored (a
    /// protected file has `.n62lock`). They are not Markdown links, so ``attachments(in:of:index:tree:)`` does not see
    /// them, yet the diagram of the note depends on them.
    static func includedFiles(
        in text: String, of note: String, tree: TreeItem, vault: Vault, session: LockSession?
    ) -> [String] {
        let blocks = VaultSession.plantUMLBlocks(in: text)
        guard !blocks.isEmpty else { return [] }
        let recorder = IncludeRecorder()
        let resolver = PlantUMLIncludeResolver { path in
            let file = VaultSession.includedFile(path, vault: vault, session: session)
            if file != .notFound {
                recorder.add(tree.item(at: path) != nil ? path : LockedAttachment.protectedName(for: path))
            }
            return file
        }
        _ = resolver.resolve(blocks: blocks, from: note)
        return recorder.paths
    }

    /// The files `text` (the text of `note`, a note that is not being protected) uses: the attachments it links to and
    /// the files its diagrams include. The latter are only looked for when the text can hold an `!include`.
    static func filesUsed(by text: String, of note: String, in context: UsageContext) -> [String] {
        attachments(in: text, of: note, index: context.index, tree: context.tree)
            + includedFiles(
                in: text, of: note, tree: context.tree, vault: context.vault, session: context.session)
    }

    /// Collects the files an `!include` read; the resolver may call its reader from another thread.
    private final class IncludeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [String] = []

        func add(_ path: String) {
            lock.lock()
            defer { lock.unlock() }
            if !found.contains(path) { found.append(path) }
        }

        var paths: [String] {
            lock.lock()
            defer { lock.unlock() }
            return found
        }
    }
}
