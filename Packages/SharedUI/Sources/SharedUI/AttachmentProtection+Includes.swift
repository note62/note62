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
        includedFiles(of: [(text, note)], tree: tree, vault: vault, session: session)
    }

    /// The same for several texts, each with the path its includes are relative to (a note, or a diagram file).
    private static func includedFiles(
        of sources: [(text: String, path: String)], tree: TreeItem, vault: Vault, session: LockSession?
    ) -> [String] {
        let blocks = sources.map { (blocks: VaultSession.plantUMLBlocks(in: $0.text), path: $0.path) }
        guard blocks.contains(where: { !$0.blocks.isEmpty }) else { return [] }
        let recorder = IncludeRecorder()
        let resolver = PlantUMLIncludeResolver { path in
            let file = VaultSession.includedFile(path, vault: vault, session: session)
            if file != .notFound {
                // Only attachments: the reader serves any text file of the vault, a note included is not one.
                // The path as the folder spells it: on a case-insensitive volume `common.puml` reads `Common.puml`.
                let plain = vault.actualPath(of: path)
                let stored =
                    tree.item(at: plain) != nil
                    ? plain : vault.actualPath(of: LockedAttachment.protectedName(for: path))
                if tree.item(at: stored)?.kind == .attachment { recorder.add(stored) }
            }
            return file
        }
        for source in blocks where !source.blocks.isEmpty {
            _ = resolver.resolve(blocks: source.blocks, from: source.path)
        }
        return recorder.paths
    }

    /// The files that the file at `path` includes with `!include`, at any depth: for a note the includes of its
    /// diagrams and of the diagrams it embeds, for a diagram file (`flow.puml`, protected or not: pass the plain path)
    /// the includes of the whole file, which the preview reads as one diagram (``DiagramFile/previewMarkdown(for:)``,
    /// as ``DiagramEmbeds`` does). The one place that tells what a file includes, for the trash and for the move.
    static func includes(
        ofFileAt path: String, text: String, tree: TreeItem, vault: Vault, session: LockSession?
    ) -> [String] {
        if let diagram = DiagramFile(fileName: VaultPath.name(of: path)) {
            return includedFiles(
                in: diagram.previewMarkdown(for: text), of: path, tree: tree, vault: vault, session: session)
        }
        let context = UsageContext(index: NoteLinkIndex(root: tree), tree: tree, vault: vault, session: session)
        return split(usedBy: text, of: path, in: context).included
    }

    /// The files `text` (the text of `note`, a note that is not being protected) uses: the attachments it links to and
    /// the files its diagrams include, also the diagrams of the diagram files it embeds (`![[flow.puml]]`, relative to
    /// the file, as the preview reads them). The includes are only looked for when a text can hold an `!include`.
    static func filesUsed(by text: String, of note: String, in context: UsageContext) -> [String] {
        let used = split(usedBy: text, of: note, in: context)
        return used.linked + used.included
    }

    /// The same as ``filesUsed(by:of:in:)``, told apart: the attachments `text` links to (their links can be redirected to
    /// an encrypted copy) and the files its diagrams include (a copy would not change what `!include` reads).
    static func split(
        usedBy text: String, of note: String, in context: UsageContext
    ) -> (linked: [String], included: [String]) {
        var sources = [(text: text, path: note)]
        let embedded = DiagramEmbeds.texts(
            in: text, from: note, index: context.index, vault: context.vault, session: context.session)
        for (embedPath, source) in embedded where PlantUMLIncludeResolver.mayContainInclude(source) {
            sources.append((source, DiagramFile.filePath(fromEmbedPath: embedPath) ?? embedPath))
        }
        return (
            attachments(in: text, of: note, index: context.index, tree: context.tree),
            includedFiles(of: sources, tree: context.tree, vault: context.vault, session: context.session)
        )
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
