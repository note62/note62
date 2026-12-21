import Foundation
import VaultKit

// The copy of a file from outside the vault into a vault (docs/09): into the Inbox, or into a folder the user picks,
// in this vault or another one.

extension VaultSession {
    /// Copies the file of the card into the Inbox folder and opens the copy as a note of the vault. The original
    /// stays as it is; the card is replaced by the copy. Returns the path of the copy, or the failure.
    @discardableResult
    public func copyExternalFileToInbox() async -> Result<String, ExternalFileFailure> {
        guard let card = externalFile else { return .failure(.copyFailed(name: "")) }
        return await copyExternalFile(card, intoFolder: captureFolder)
    }

    /// Copies the file of `card` into `folder` (`""` is the root) of this vault and opens the copy as a note. The
    /// card is shown in this window, or in the window of another vault that asks for the copy (it closes its own).
    /// A note takes the local files it links to along (``textWithAttachments(of:title:intoFolder:)``).
    @discardableResult
    public func copyExternalFile(
        _ card: ExternalFileCard, intoFolder folder: String
    ) async -> Result<String, ExternalFileFailure> {
        guard !card.isCopying else { return .failure(.copyFailed(name: "")) }
        let failure = ExternalFileFailure.copyFailed(name: card.name)
        card.isCopying = true
        defer { card.isCopying = false }
        let shownHere = externalFile === card
        let (title, ext) = ExternalFilePlacement.copyName(of: card.url)
        let isNote = ExternalFileTypes.isMarkdown(card.url)
        do {
            let text = isNote ? await textWithAttachments(of: card, title: title, intoFolder: folder) : card.text
            let path = try await writeCapturedNote(
                title: title, text: text, folder: folder, fileExtension: ext, encrypting: isNote,
                verbatim: isNote ? nil : card.data)
            // The card may have been closed or replaced, or the user may have gone elsewhere, while the copy was
            // written: the copy stays in the vault and nothing newer is taken from the user (also a file that is
            // still being read: it replaces the card once it is read). A copy for another window is always shown there.
            if externalFile === card, externalReads.inProgress == 0 {
                dropExternalFile(because: "copied into the vault")
                open(path)
            } else if !shownHere {
                open(path)
            }
            return .success(path)
        } catch {
            return .failure(failure)
        }
    }

    /// The text of the copy of a note: the local files it links to, from the folder of the note or below it, are
    /// stored as attachments of the copy (docs/05; limits and names as for a pasted file) and the links to them point
    /// there. Other links stay. A file that cannot be stored (see ``attachmentFailure``) keeps its old link. Without
    /// access to the folder of the note the user is asked for it once; refusing copies the note without the files.
    func textWithAttachments(of card: ExternalFileCard, title: String, intoFolder folder: String) async -> String {
        let text = card.text
        let references = await OffMain.job { ExternalAttachments.references(in: text) }.value
        guard !references.isEmpty else { return text }
        let source = card.url.deletingLastPathComponent()
        let access = await sourceAccess(to: source)
        let files = await OffMain.job { ExternalAttachments.existingFiles(of: references, inFolder: source) }.value
        guard !files.isEmpty else { return text }
        // A note of a locked folder is written encrypted: its attachments are too (`storeAttachments` looks at the name).
        refreshLockedFolders()
        let noteSuffix = isInLockedFolder(folder) ? LockedNoteName.suffix : ".md"
        let futureNote = VaultPath.join(folder, VaultSession.fileName(forTitle: title) + noteSuffix)
        attachmentFailure = nil
        var stored: [String: String] = [:]  // by the key of the path in the link
        var byFile: [String: String?] = [:]  // by the identity of the file: its copy, nil when it could not be stored
        for reference in references {
            let key = ExternalAttachments.key(reference.path)
            guard stored[key] == nil, let file = files[key] else { continue }
            if byFile[file.identity] == nil {
                byFile[file.identity] = .some(storeAttachments([.file(file.url)], forNote: futureNote).first)
            }
            stored[key] = byFile[file.identity] ?? nil
        }
        withExtendedLifetime(access) {}
        guard !stored.isEmpty else { return text }
        let names = stored
        return await OffMain.job {
            ExternalAttachments.rewritten(text, references: references) { reference in
                guard let path = names[ExternalAttachments.key(reference.path)] else { return nil }
                if reference.isWiki { return VaultPath.name(of: path) + reference.suffix }
                let target = AttachmentLink.relativePath(from: futureNote, to: path)
                    .split(separator: "/", omittingEmptySubsequences: false)
                    .map { AttachmentLink.encodedSegment(String($0)) }.joined(separator: "/")
                return target + reference.suffix
            }
        }.value
    }

    /// Keeps access to the folder of the note while its files are read. A sandboxed app opened the file, not its folder:
    /// when the folder cannot be listed the user is asked for it (`NoteLinkOpener.folderAccessRequest`).
    private func sourceAccess(to folder: URL) async -> SecurityScope? {
        let readable = await OffMain.job { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil }
            .value
        guard !readable, let request = NoteLinkOpener.shared.folderAccessRequest,
            let granted = await request(folder)
        else { return nil }
        return SecurityScope(url: granted)
    }

    /// The folders of the vault a copy can go into, in the order of the tree: `("", 0)` for the root and each folder
    /// with its depth. Folders that hold attachments or the data of the app are not offered.
    public var copyTargetFolders: [(path: String, depth: Int)] {
        var result: [(path: String, depth: Int)] = [("", 0)]
        func walk(_ item: TreeItem, depth: Int) {
            for child in item.children where child.isFolder {
                guard child.name != AttachmentNaming.folderName, !child.name.hasPrefix(".") else { continue }
                result.append((child.id, depth))
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 1)
        return result
    }

    /// The folder a copy goes into by default: the folder selected in the tree (the folder of a selected note), else
    /// the root.
    public var defaultCopyFolder: String {
        guard let selection, let item = root.item(at: selection) else { return "" }
        return item.isFolder ? selection : VaultPath.parent(of: selection)
    }
}
