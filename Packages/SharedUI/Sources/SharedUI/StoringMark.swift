import CryptoKit
import Foundation
import LockKit
import MarkdownKit
import VaultKit

/// What tells that a draft (``DrawingDrafts``) was stored: the folder of the note it went to, and the content.
struct StoringMark: Codable, Sendable {
    var folder: String
    /// SHA-256 of the readable file.
    var digest: String

    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension VaultSession {
    /// Whether the file of `mark` lies beside the notes of its folder and one of them, written since `date`, links to
    /// that very file. The draft is removed then, so every doubt says no: a file without its note (the app ended before
    /// the link was written), a note that cannot be read or is not downloaded, a vault that cannot be read whole, and a
    /// file whose name another file of the vault has too.
    func holdsStored(_ mark: StoringMark, since date: Date) async -> Bool {
        let vault = vault
        return await OffMain.job { StoredCapture(vault: vault, mark: mark, since: date).isShown }.value
    }
}

/// The search for a capture that was stored right before the app ended.
private struct StoredCapture {
    let vault: Vault
    let mark: StoringMark
    let since: Date

    var isShown: Bool {
        // A try that failed may have left the same file under another name: any of them counts.
        let directory = VaultPath.join(mark.folder, AttachmentNaming.folderName)
        let names = vault.itemNames(in: directory).filter { name in
            data(of: VaultPath.join(directory, name)).map(StoringMark.digest) == mark.digest
        }
        guard !names.isEmpty, case .success(let tree) = VaultSession.scanInventory(vault),
            let folder = mark.folder.isEmpty ? tree : tree.item(at: mark.folder)
        else { return false }
        let stored = Set(names.map { VaultPath.normalized(VaultPath.join(directory, $0)) })
            .filter { Self.count(ofFilesNamedLike: VaultPath.name(of: $0), in: tree) == 1 }
        guard !stored.isEmpty else { return false }
        let index = NoteLinkIndex(root: tree)
        return folder.children.contains { note in
            guard note.kind == .note, !note.isLocked, let data = data(of: note.id), let text = NoteText.decode(data)
            else { return false }
            return Self.links(of: text).contains { link in
                let isWikilink = link.kind == .wikilink || link.kind == .embed
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: isWikilink, from: note.id)
                return target.map { stored.contains(VaultPath.normalized($0.path)) } ?? false
            }
        }
    }

    /// The content of the file at `path` when it is on this device and was written since the mark.
    private func data(of path: String) -> Data? {
        guard vault.isDownloaded(path), let url = try? vault.url(for: path),
            let written = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
            // The clock of the file system may be a little behind.
            written >= since.addingTimeInterval(-5)
        else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// The links that `text` shows. A definition (`[label]: path`) shows nothing by itself.
    private static func links(of text: String) -> [Link] {
        let document = MarkdownDocument(text)
        return document.links.filter { link in
            guard !link.isExternal, !link.target.isEmpty else { return false }
            guard link.kind == .markdown || link.kind == .image, let label = link.textRange,
                let target = link.targetRange, label.upperBound <= target.lowerBound
            else { return true }
            return !document.substring(label.upperBound..<target.lowerBound).hasPrefix("]:")
        }
    }

    /// How many files of the vault a link with `name` could mean (a protected one goes by its plain name).
    private static func count(ofFilesNamedLike name: String, in item: TreeItem) -> Int {
        let plain = LockedAttachment.plainName(of: item.name) ?? item.name
        let own = !item.isFolder && VaultPath.folded(plain) == VaultPath.folded(name) ? 1 : 0
        return item.children.reduce(own) { $0 + count(ofFilesNamedLike: name, in: $1) }
    }
}

extension Vault {
    /// The names of what lies in `folder`, without hidden files; none when it cannot be listed.
    fileprivate func itemNames(in folder: String) -> [String] {
        guard let url = try? url(for: folder),
            let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
        else { return [] }
        return names.filter { !$0.hasPrefix(".") }
    }
}
