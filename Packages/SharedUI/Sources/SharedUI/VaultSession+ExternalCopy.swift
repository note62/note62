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
    /// The file is copied as it is: the links of a note stay as they were (the files they name are not copied, #787).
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
            let path = try await writeCapturedNote(
                title: title, text: card.text, folder: folder, fileExtension: ext, encrypting: isNote,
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
