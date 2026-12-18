import Foundation
import LockKit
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
    /// A note takes the local files it refers to along (docs/05); a diagram or a CSV is copied byte for byte.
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
        // The files next to the note are read while the user allows the folder (the sandbox opens the file only).
        let access = isNote ? await folderAccess(for: card) : nil
        defer { withExtendedLifetime(access) {} }
        do {
            let text = isNote ? textWithAttachments(of: card, intoFolder: folder, title: title) : card.text
            let path = try await writeCapturedNote(
                title: title, text: text, folder: folder, fileExtension: ext, encrypting: isNote,
                verbatim: isNote ? nil : card.data)
            // The card may have been closed or replaced, or the user may have gone elsewhere, while the copy was
            // written: the copy stays in the vault and nothing newer is taken from the user. A copy for another
            // window is always shown there.
            if externalFile === card {
                externalFile = nil
                open(path)
            } else if !shownHere {
                open(path)
            }
            return .success(path)
        } catch {
            return .failure(failure)
        }
    }

    /// Access to the folder of the file of `card`, when the note may refer to files and the folder cannot be read yet:
    /// the user is asked once (the answer is the folder, or a folder above it). `nil` when nothing is needed or the user
    /// does not allow it; the copy is then made without the files.
    private func folderAccess(for card: ExternalFileCard) async -> SecurityScope? {
        let folder = card.url.deletingLastPathComponent()
        guard ExternalFileAttachments.mayReferenceFiles(card.text),
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == nil,
            let request = card.requestFolderAccess, let granted = await request(folder)
        else { return nil }
        let same =
            granted.resolvingSymlinksInPath().standardizedFileURL
            == folder.resolvingSymlinksInPath().standardizedFileURL
        guard same || ExternalFilePlacement.relativePath(of: folder, inFolder: granted) != nil else { return nil }
        return SecurityScope(url: granted)
    }

    /// The text of the note of `card` for a copy in `folder`: the local files it refers to are stored as attachments
    /// of the future note, like files dropped on a note, and the references say where they are. What cannot be stored
    /// (too big, unreadable) stays referenced as it was.
    private func textWithAttachments(of card: ExternalFileCard, intoFolder folder: String, title: String) -> String {
        let references = ExternalFileAttachments.references(
            in: card.text, folder: card.url.deletingLastPathComponent(), excluding: card.url)
        guard !references.isEmpty else { return card.text }
        refreshLockedFolders()
        let notePath = VaultPath.join(folder, VaultSession.fileName(forTitle: title) + ".md")
        // In a locked folder the attachments are encrypted as those of a locked note are.
        let storing = isInLockedFolder(folder) ? notePath + "." + LockedFile.pathExtension : notePath
        attachmentFailure = nil
        var stored: [URL: String] = [:]
        for file in ExternalFileAttachments.files(of: references) {
            if let path = storeAttachments([.file(file)], forNote: storing).first { stored[file] = path }
        }
        return ExternalFileAttachments.rewritten(card.text, references: references, stored: stored, note: notePath)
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
