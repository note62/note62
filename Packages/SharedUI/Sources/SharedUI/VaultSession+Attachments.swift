import EditorKit
import Foundation
import LockKit
import VaultKit

/// Something that becomes an attachment of a note.
public enum AttachmentSource: Sendable, Equatable {
    /// A file (from the pasteboard or a drop); the original stays where it is.
    case file(URL)
    /// An image without a file (a screenshot on the pasteboard).
    case image(Data, fileExtension: String)
}

/// An attachment that could not be stored. The app shows its own localized text around `name` and `message`.
public struct AttachmentFailure: Equatable, Sendable {
    /// The file name, or `nil` when it is not known (a pasted image).
    public let name: String?
    /// The system description of the problem.
    public let message: String
}

extension VaultSession {
    // MARK: - Into a note

    /// Stores `sources` as attachments of the note `note` (docs/05): into `attachments/` next to the note, named
    /// `<name>-YYYY-MM-DD-HHMM.<extension>` and unique in the whole vault. Returns the vault paths of what was
    /// stored; a source that fails is reported in ``attachmentFailure`` and the others still go on.
    @discardableResult
    public func storeAttachments(_ sources: [AttachmentSource], forNote note: String) -> [String] {
        let folder = VaultPath.join(VaultPath.parent(of: note), AttachmentNaming.folderName)
        let noteName = ((VaultPath.name(of: note)) as NSString).deletingPathExtension
        var taken = root.fileNames
        var stored: [String] = []
        for source in sources {
            let data: Data
            let base: String
            let fileExtension: String
            switch source {
            case .file(let url):
                guard let contents = read(url) else { continue }
                data = contents
                base = url.deletingPathExtension().lastPathComponent
                fileExtension = AttachmentNaming.cleanExtension(url.pathExtension)
            case .image(let bytes, let imageExtension):
                data = bytes
                base = noteName
                fileExtension = AttachmentNaming.cleanExtension(imageExtension)
            }
            let date = now()
            let path = create(data, inFolder: folder, failureName: base, taken: &taken) { isTaken in
                AttachmentNaming.uniqueName(base: base, fileExtension: fileExtension, date: date, isTaken: isTaken)
            }
            if let path { stored.append(path) }
        }
        return stored
    }

    /// The text to insert in the note `note` for `sources`: one link per stored attachment, one per line. `nil`
    /// when nothing could be stored.
    public func attachmentLinks(for sources: [AttachmentSource], inNote note: String) -> String? {
        let paths = storeAttachments(sources, forNote: note)
        guard !paths.isEmpty else { return nil }
        return paths.map { AttachmentLink.text(for: $0, from: note, style: attachmentLinkStyle) }
            .joined(separator: "\n")
    }

    /// Makes the editor of the open note take pasted and dropped files and images.
    func connectAttachments(of note: OpenNote) {
        let path = note.path
        note.editor.attachmentProvider = { [weak self] attachment in
            guard let self else { return nil }
            switch attachment {
            case .files(let urls): return attachmentLinks(for: urls.map { .file($0) }, inNote: path)
            case .image(let data, let fileExtension):
                return attachmentLinks(for: [.image(data, fileExtension: fileExtension)], inNote: path)
            }
        }
    }

    /// Closes the attachment that is shown and shows the open note again.
    public func closeAttachment() {
        openAttachmentPath = nil
    }

    // MARK: - Into the tree

    /// Copies files dropped on the folder `folder` (`""` is the vault root) into it under their own names; a name
    /// that exists gets `-2`, `-3`, ... before the extension. Returns the vault paths of the copies.
    @discardableResult
    public func importFiles(_ urls: [URL], intoFolder folder: String) -> [String] {
        guard folder.isEmpty || root.item(at: folder)?.isFolder == true else { return [] }
        refreshLockedFolders()
        var taken = Set((root.item(at: folder)?.children ?? []).map { VaultPath.folded($0.name) })
        var stored: [String] = []
        for url in urls where url.isFileURL {
            guard var data = read(url) else { continue }
            let name = url.lastPathComponent
            // The name of the copy follows the rules of attachments: no hidden file (a leading dot), no characters
            // that break links.
            let stem = AttachmentNaming.sanitized((name as NSString).deletingPathExtension)
            var fileExtension = AttachmentNaming.sanitized((name as NSString).pathExtension, fallback: "")
            // A note dropped into a protected folder is encrypted before it is written; without the keys it is
            // refused (never stored as plain text).
            if fileExtension.lowercased() == "md", isInLockedFolder(folder) {
                guard let key = try? locks.publicKey(), let encrypted = try? LockedFile.encrypt(data, to: key) else {
                    attachmentFailure = AttachmentFailure(
                        name: name, message: String(localized: "The keys of the protected notes cannot be read."))
                    continue
                }
                data = encrypted
                fileExtension = "md." + LockedFile.pathExtension
            }
            let path = create(data, inFolder: folder, failureName: name, taken: &taken) { isTaken in
                AttachmentNaming.firstFree(stem: stem, fileExtension: fileExtension, isTaken: isTaken)
            }
            if let path { stored.append(path) }
        }
        if let first = stored.first {
            if !folder.isEmpty { expanded.insert(folder) }
            expandAncestors(of: first)
            selection = first
        }
        return stored
    }

    // MARK: - Helpers

    /// The biggest file that is stored as an attachment (bytes).
    nonisolated static let maxAttachmentSize = 256 * 1024 * 1024

    /// The refusal of a file over `maxAttachmentSize`; the limit is written by the formatter in the language of the
    /// user (it is 256 MiB, which the binary style shows as "256 MB"), never typed into the text.
    nonisolated static func tooLargeMessage(limit: Int = maxAttachmentSize) -> String {
        let size = Int64(limit).formatted(.byteCount(style: .binary))
        return String(localized: "The file is larger than \(size).")
    }

    /// The contents of a file the user handed over; a folder or an unreadable file is a failure.
    private func read(_ url: URL) -> Data? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "A folder."])
            }
            // The file is read here, on the calling thread (the editor asks for the link of a paste at once): a file
            // that is too big is refused instead of freezing the window.
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.maxAttachmentSize {
                throw CocoaError(
                    .fileReadTooLarge,
                    userInfo: [NSLocalizedDescriptionKey: Self.tooLargeMessage()])
            }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            attachmentFailure = AttachmentFailure(
                name: url.lastPathComponent, message: (error as NSError).localizedDescription)
            return nil
        }
    }

    /// Writes `data` under the first free name. A name that was free in the tree but was taken on disk meanwhile
    /// (a file the watcher has not reported yet, another writer) is skipped.
    private func create(
        _ data: Data, inFolder folder: String, failureName: String, taken: inout Set<String>,
        makeName: ((String) -> Bool) -> String
    ) -> String? {
        var extra = Set<String>()
        for _ in 0..<100 {
            let known = taken
            let fileName = makeName { known.contains($0) || extra.contains($0) }
            let path = VaultPath.join(folder, fileName)
            do {
                try vault.createFile(data, at: path)
                taken.insert(VaultPath.folded(fileName))
                addToTree(path)
                return path
            } catch VaultError.alreadyExists {
                extra.insert(VaultPath.folded(fileName))
            } catch {
                attachmentFailure = AttachmentFailure(
                    name: failureName, message: (error as NSError).localizedDescription)
                return nil
            }
        }
        attachmentFailure = AttachmentFailure(name: failureName, message: String(localized: "No free name was found."))
        return nil
    }

    /// Shows a file that was just written in the tree without waiting for the watcher.
    private func addToTree(_ path: String) {
        let item = TreeItem(
            id: path, name: VaultPath.name(of: path),
            kind: (path as NSString).pathExtension.lowercased() == "md"
                || LockedNoteName.isLocked(VaultPath.name(of: path))
                ? .note : .attachment)
        // The folders that do not exist yet in the tree (`attachments` of a note) come with the file.
        var current = VaultPath.parent(of: path)
        var wrapped = item
        while !current.isEmpty, root.item(at: current) == nil {
            wrapped = TreeItem(
                id: current, name: VaultPath.name(of: current), kind: .folder, children: [wrapped])
            current = VaultPath.parent(of: current)
        }
        if let updated = root.replacing(path: wrapped.id, with: wrapped) { setRoot(updated) }
    }
}
